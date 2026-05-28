unit MQTT.Broker;

interface

uses
  System.SysUtils, System.Classes, System.DateUtils, System.StrUtils,
  System.Generics.Collections, System.SyncObjs, System.Math,
  IdTCPServer, IdContext, IdGlobal, IdException,
  MQTT.Types, MQTT.Packets, MQTT.TopicTree, MQTT.SessionStore;


type
  TMQTTBroker = class;

  TMQTTClientSession = class
  private
    FClientID:        string;
    FVersion:         TMQTTVersion;
    FContext:         TIdContext;
    FConnected:       Boolean;
    FCleanStart:      Boolean;
    FKeepAlive:       Word;
    FLastPkt:         TDateTime;
    FIDCounter:       Word;
    FWriteLock:       TCriticalSection;
    FIDLock:          TCriticalSection;
    FHasWill:         Boolean;
    FWill:            TMQTTWill;
    FCleanDisconnect: Boolean;
    function NextPacketID: Word;
  public
    constructor Create(AContext: TIdContext);
    destructor Destroy; override;
    procedure SendPacket(APacket: TMQTTPacket);
    property ClientID:        string       read FClientID        write FClientID;
    property Version:         TMQTTVersion read FVersion         write FVersion;
    property Connected:       Boolean      read FConnected       write FConnected;
    property CleanStart:      Boolean      read FCleanStart      write FCleanStart;
    property KeepAlive:       Word         read FKeepAlive       write FKeepAlive;
    property LastPkt:         TDateTime    read FLastPkt         write FLastPkt;
    property HasWill:         Boolean      read FHasWill         write FHasWill;
    property Will:            TMQTTWill    read FWill            write FWill;
    property CleanDisconnect: Boolean      read FCleanDisconnect write FCleanDisconnect;
    property Context:         TIdContext   read FContext;
  end;

  TOnBrokerLog        = reference to procedure(const AMsg: string);
  TOnClientConnect    = reference to procedure(const AClientID: string);
  TOnClientDisconnect = reference to procedure(const AClientID: string);
  TOnBrokerMessage    = reference to procedure(const AClientID, ATopic: string;
                          const APayload: TBytes; AQoS: TMQTTQoS);
  TOnBrokerSubscribe  = reference to procedure(const AClientID, ATopic: string; AQoS: TMQTTQoS);
  TOnBrokerAuth       = reference to function(const AClientID, AUsername: string;
                          const APassword: TBytes): Boolean;

  TMQTTBroker = class
  private
    FServer:       TIdTCPServer;
    FSessions:     TDictionary<string, TMQTTClientSession>;
    FTopicTree:    TMQTTTopicTree;
    FSessionStore: TMQTTSessionStore;
    FLock:         TCriticalSection;
    FOnLog:        TOnBrokerLog;
    FOnConnect:    TOnClientConnect;
    FOnDisconnect: TOnClientDisconnect;
    FOnMessage:    TOnBrokerMessage;
    FOnSubscribe:  TOnBrokerSubscribe;
    FOnAuth:       TOnBrokerAuth;
    procedure DoLog(const AMsg: string);
    function  GetSession(AContext: TIdContext): TMQTTClientSession;
    function  GetSessionByID(const AClientID: string): TMQTTClientSession;
    procedure Deliver(const ATopic, APublisherID: string; const APayload: TBytes;
                      AQoS: TMQTTQoS; ARetain: Boolean = False);
    procedure DeliverToSession(ASession: TMQTTClientSession; const ATopic: string;
                               const APayload: TBytes; AQoS: TMQTTQoS; ARetain, ADup: Boolean);
    procedure HandleConnect(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTConnectPacket);
    procedure HandlePublish(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTPublishPacket);
    procedure HandleSubscribe(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTSubscribePacket);
    procedure HandleUnsubscribe(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTUnsubscribePacket);
    procedure HandleAck(ASession: TMQTTClientSession; APacket: TMQTTAckPacket);
    procedure HandlePingReq(ASession: TMQTTClientSession);
    // Indy callbacks
    procedure OnServerConnect(AContext: TIdContext);
    procedure OnServerDisconnect(AContext: TIdContext);
    procedure OnServerExecute(AContext: TIdContext);
    procedure OnServerException(AContext: TIdContext; AException: Exception);
  public
    constructor Create;
    destructor Destroy; override;
    procedure Start(APort: Integer = MQTT_DEFAULT_PORT);
    procedure Stop;
    property OnLog:        TOnBrokerLog        read FOnLog       write FOnLog;
    property OnConnect:    TOnClientConnect    read FOnConnect    write FOnConnect;
    property OnDisconnect: TOnClientDisconnect read FOnDisconnect write FOnDisconnect;
    property OnMessage:    TOnBrokerMessage    read FOnMessage    write FOnMessage;
    property OnSubscribe:  TOnBrokerSubscribe  read FOnSubscribe  write FOnSubscribe;
    property OnAuth:       TOnBrokerAuth       read FOnAuth       write FOnAuth;
    property TopicTree:    TMQTTTopicTree      read FTopicTree;
    property SessionStore: TMQTTSessionStore   read FSessionStore;
  end;

implementation

uses
  IdIOHandler;

{ Utility }

function ReadRawMQTTPacket(AHandler: TIdIOHandler): TBytes;
var
  LFirst:  Byte;
  LB:      Byte;
  LRL:     array[0..3] of Byte;
  LRLLen:  Cardinal;
  LRemain: Cardinal;
  LMul:    Cardinal;
  LBody:   TIdBytes;
begin
  LFirst  := AHandler.ReadByte;
  LRemain := 0;
  LMul    := 1;
  LRLLen  := 0;
  repeat
    LB := AHandler.ReadByte;
    LRL[LRLLen] := LB;
    Inc(LRLLen);
    LRemain := LRemain + (LB and $7F) * LMul;
    LMul    := LMul * 128;
    if LRLLen > 4 then
      raise EMQTTProtocolError.Create('Remaining length too large');
  until (LB and $80) = 0;

  SetLength(Result, 1 + LRLLen + LRemain);
  Result[0] := LFirst;
  if LRLLen > 0 then
    Move(LRL[0], Result[1], LRLLen);
  if LRemain > 0 then
  begin
    AHandler.ReadBytes(LBody, LRemain, False);
    Move(LBody[0], Result[1 + LRLLen], LRemain);
  end;
end;

{ TMQTTClientSession }

constructor TMQTTClientSession.Create(AContext: TIdContext);
begin
  inherited Create;
  FContext   := AContext;
  FConnected := False;
  FCleanStart:= True;
  FKeepAlive := 60;
  FLastPkt   := Now;
  FIDCounter := 0;
  FWriteLock := TCriticalSection.Create;
  FIDLock    := TCriticalSection.Create;
end;

destructor TMQTTClientSession.Destroy;
begin
  FWriteLock.Free;
  FIDLock.Free;
  inherited;
end;

function TMQTTClientSession.NextPacketID: Word;
begin
  FIDLock.Enter;
  try
    Inc(FIDCounter);
    if FIDCounter = 0 then FIDCounter := 1;
    Result := FIDCounter;
  finally
    FIDLock.Leave;
  end;
end;

procedure TMQTTClientSession.SendPacket(APacket: TMQTTPacket);
var
  LBuf:   TBytesStream;
  LBytes: TBytes;
begin
  LBuf := TBytesStream.Create;
  try
    APacket.WriteTo(LBuf);
    LBytes := Copy(LBuf.Bytes, 0, LBuf.Size);
  finally
    LBuf.Free;
  end;
  FWriteLock.Enter;
  try
    FContext.Connection.IOHandler.Write(TIdBytes(LBytes));
  finally
    FWriteLock.Leave;
  end;
end;

{ TMQTTBroker }

constructor TMQTTBroker.Create;
begin
  inherited;
  FSessions     := TDictionary<string, TMQTTClientSession>.Create;
  FTopicTree    := TMQTTTopicTree.Create;
  FSessionStore := TMQTTSessionStore.Create;
  FLock         := TCriticalSection.Create;

  FServer := TIdTCPServer.Create(nil);
  FServer.OnConnect    := OnServerConnect;
  FServer.OnDisconnect := OnServerDisconnect;
  FServer.OnExecute    := OnServerExecute;
  FServer.OnException  := OnServerException;
end;

destructor TMQTTBroker.Destroy;
begin
  Stop;
  FServer.Free;
  FSessions.Free;
  FTopicTree.Free;
  FSessionStore.Free;
  FLock.Free;
  inherited;
end;

procedure TMQTTBroker.Start(APort: Integer);
begin
  FServer.DefaultPort := APort;
  FServer.Active      := True;
  DoLog(Format('Broker started on port %d', [APort]));
end;

procedure TMQTTBroker.Stop;
begin
  if FServer.Active then
  begin
    FServer.Active := False;
    DoLog('Broker stopped');
  end;
end;

procedure TMQTTBroker.DoLog(const AMsg: string);
begin
  if Assigned(FOnLog) then
    FOnLog('[' + FormatDateTime('hh:nn:ss', Now) + '] ' + AMsg);
end;

function TMQTTBroker.GetSession(AContext: TIdContext): TMQTTClientSession;
begin
  Result := TMQTTClientSession(AContext.Data);
end;

function TMQTTBroker.GetSessionByID(const AClientID: string): TMQTTClientSession;
begin
  FLock.Enter;
  try
    if not FSessions.TryGetValue(AClientID, Result) then
      Result := nil;
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTBroker.OnServerConnect(AContext: TIdContext);
begin
  AContext.Data := TMQTTClientSession.Create(AContext);
  DoLog(Format('TCP connect from %s', [AContext.Binding.PeerIP]));
end;

procedure TMQTTBroker.OnServerDisconnect(AContext: TIdContext);
var
  LSession:  TMQTTClientSession;
  LClientID: string;
begin
  LSession := GetSession(AContext);
  if LSession = nil then Exit;

  AContext.Data := nil;
  LClientID     := LSession.ClientID;

  if LClientID <> '' then
  begin
    // Publish Last Will if disconnect was not clean
    if LSession.HasWill and not LSession.CleanDisconnect then
    begin
      DoLog(Format('[%s] publishing LWT to %s', [LClientID, LSession.Will.Topic]));
      Deliver(LSession.Will.Topic, '', LSession.Will.Payload, LSession.Will.QoS, LSession.Will.Retain);
      if LSession.Will.Retain then
        FTopicTree.SetRetained(LSession.Will.Topic, LSession.Will.Payload);
    end;

    FLock.Enter;
    try
      var LCurrent: TMQTTClientSession;
      if FSessions.TryGetValue(LClientID, LCurrent) and (LCurrent = LSession) then
        FSessions.Remove(LClientID);
    finally
      FLock.Leave;
    end;

    if LSession.CleanStart then
    begin
      // Clean session: wipe subscriptions and stored session data immediately
      FTopicTree.UnsubscribeAll(LClientID);
      FSessionStore.Remove(LClientID);
    end;
    // Persistent session: subscriptions stay in topic tree so messages published
    // while the client is offline get queued. On reconnect HandleConnect clears
    // and restores them from the session store.

    DoLog(Format('[%s] disconnected', [LClientID]));
    if Assigned(FOnDisconnect) then
      FOnDisconnect(LClientID);
  end;

  LSession.Free;
end;

procedure TMQTTBroker.OnServerException(AContext: TIdContext; AException: Exception);
begin
  var LSession := GetSession(AContext);
  var LID := 'unknown';
  if Assigned(LSession) and (LSession.ClientID <> '') then
    LID := LSession.ClientID;
  if not (AException is EIdConnClosedGracefully) then
    DoLog(Format('[%s] exception: %s', [LID, AException.Message]));
end;

procedure TMQTTBroker.OnServerExecute(AContext: TIdContext);
var
  LSession: TMQTTClientSession;
  LRaw:     TBytes;
  LStream:  TBytesStream;
  LPacket:  TMQTTPacket;
begin
  LSession := GetSession(AContext);
  if LSession = nil then
  begin
    AContext.Connection.Disconnect;
    Exit;
  end;

  try
    AContext.Connection.IOHandler.CheckForDataOnSource(100);

    if AContext.Connection.IOHandler.InputBufferIsEmpty then
    begin
      if (LSession.KeepAlive > 0) and LSession.Connected then
        if SecondsBetween(Now, LSession.LastPkt) > Round(LSession.KeepAlive * 1.5) then
        begin
          DoLog(Format('[%s] keep-alive timeout', [LSession.ClientID]));
          AContext.Connection.Disconnect;
        end;
      Exit;
    end;

    LRaw    := ReadRawMQTTPacket(AContext.Connection.IOHandler);
    LStream := TBytesStream.Create(LRaw);
    try
      LPacket := TMQTTCodec.ReadPacket(LStream, LSession.Version);
    finally
      LStream.Free;
    end;

    if LPacket = nil then Exit;
    try
      LSession.LastPkt := Now;
      case LPacket.PacketType of
        ptConnect:
          if LSession.Connected then
            AContext.Connection.Disconnect  // duplicate CONNECT is a protocol violation
          else
            HandleConnect(AContext, LSession, TMQTTConnectPacket(LPacket));
        ptPublish:     HandlePublish(AContext, LSession, TMQTTPublishPacket(LPacket));
        ptSubscribe:   HandleSubscribe(AContext, LSession, TMQTTSubscribePacket(LPacket));
        ptUnsubscribe: HandleUnsubscribe(AContext, LSession, TMQTTUnsubscribePacket(LPacket));
        ptPuback, ptPubrec, ptPubrel, ptPubcomp:
                       HandleAck(LSession, TMQTTAckPacket(LPacket));
        ptPingreq:     HandlePingReq(LSession);
        ptDisconnect:
          begin
            LSession.CleanDisconnect := True;
            DoLog(Format('[%s] DISCONNECT received', [LSession.ClientID]));
            AContext.Connection.Disconnect;
          end;
      end;
    finally
      LPacket.Free;
    end;
  except
    on E: EIdConnClosedGracefully do
      ;
    on E: Exception do
    begin
      DoLog(Format('Error: %s', [E.Message]));
      AContext.Connection.Disconnect;
    end;
  end;
end;

procedure TMQTTBroker.HandleConnect(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTConnectPacket);
var
  LClientID:       string;
  LConnack:        TMQTTConnackPacket;
  LOldSess:        TMQTTClientSession;
  LSessData:       TMQTTSessionData;
  LSessionPresent: Boolean;
  LSubArr:         TArray<TMQTTSubscription>;
  LSub:            TMQTTSubscription;
  LPending:        TArray<TMQTTPendingMsg>;
  LMsg:            TMQTTPendingMsg;
  LPub:            TMQTTPublishPacket;
begin
  LClientID := APacket.Options.ClientID;
  if LClientID = '' then
    LClientID := 'auto-' + IntToStr(TThread.GetTickCount64 mod $FFFF);

  if Assigned(FOnAuth) and (APacket.Options.HasUsername or APacket.Options.HasPassword) then
    if not FOnAuth(LClientID, APacket.Options.Username, APacket.Options.Password) then
    begin
      LConnack := TMQTTConnackPacket.Create;
      try
        LConnack.Version    := APacket.Options.Version;
        LConnack.ReasonCode := MQTT_RC_BAD_CREDENTIALS;
        ASession.SendPacket(LConnack);
      finally
        LConnack.Free;
      end;
      ACtx.Connection.Disconnect;
      Exit;
    end;

  ASession.ClientID        := LClientID;
  ASession.Version         := APacket.Options.Version;
  ASession.KeepAlive       := APacket.Options.KeepAlive;
  ASession.CleanStart      := APacket.Options.CleanStart;
  ASession.HasWill         := APacket.Options.HasWill;
  ASession.Will            := APacket.Options.Will;
  ASession.CleanDisconnect := False;

  // Displace any existing active session for this ClientID
  LOldSess := GetSessionByID(LClientID);
  if Assigned(LOldSess) and (LOldSess <> ASession) then
  begin
    DoLog(Format('Displacing existing session: %s', [LClientID]));
    LOldSess.CleanDisconnect := True; // prevent LWT for displaced session
    LOldSess.Context.Connection.Disconnect;
  end;

  FLock.Enter;
  try
    FSessions.AddOrSetValue(LClientID, ASession);
  finally
    FLock.Leave;
  end;

  // Persistent session management
  LSessionPresent := False;
  LSessData       := nil;
  if APacket.Options.CleanStart then
  begin
    FSessionStore.Remove(LClientID);
    FTopicTree.UnsubscribeAll(LClientID);
  end else
  begin
    LSessionPresent := FSessionStore.Has(LClientID);
    LSessData       := FSessionStore.GetOrCreate(LClientID, APacket.Options.Version);
    if LSessionPresent then
    begin
      // Clear first to avoid duplicates (subs were kept in tree while offline)
      FTopicTree.UnsubscribeAll(LClientID);
      LSubArr := LSessData.GetSubscriptions;
      for LSub in LSubArr do
        FTopicTree.Subscribe(LClientID, LSub);
    end;
  end;

  ASession.Connected := True;

  LConnack := TMQTTConnackPacket.Create;
  try
    LConnack.Version        := APacket.Options.Version;
    LConnack.ReasonCode     := MQTT_RC_SUCCESS;
    LConnack.SessionPresent := LSessionPresent;
    ASession.SendPacket(LConnack);
  finally
    LConnack.Free;
  end;

  DoLog(Format('[%s] CONNECT v%s keepalive=%ds session=%s from %s',
    [LClientID,
     IfThen(APacket.Options.Version = mqttv311, '3.1.1', '5.0'),
     APacket.Options.KeepAlive,
     IfThen(LSessionPresent, 'resumed', 'new'),
     ACtx.Binding.PeerIP]));

  if Assigned(FOnConnect) then
    FOnConnect(LClientID);

  // Drain queued offline messages for reconnected persistent client
  if LSessionPresent and (LSessData <> nil) then
  begin
    LPending := LSessData.DrainPending;
    for LMsg in LPending do
    begin
      LPub := TMQTTPublishPacket.Create;
      try
        LPub.Topic     := LMsg.Topic;
        LPub.Payload   := LMsg.Payload;
        LPub.QoS       := LMsg.QoS;
        LPub.Retain    := LMsg.Retain;
        LPub.Duplicate := LMsg.DupCount > 0;
        LPub.Version   := ASession.Version;
        if LMsg.QoS in [qos1, qos2] then
          LPub.PacketID := ASession.NextPacketID;
        try
          ASession.SendPacket(LPub);
        except
          // Client may disconnect before we finish draining
        end;
      finally
        LPub.Free;
      end;
    end;
    if Length(LPending) > 0 then
      DoLog(Format('[%s] delivered %d queued offline messages', [LClientID, Length(LPending)]));
  end;
end;

procedure TMQTTBroker.HandlePublish(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTPublishPacket);
var
  LAck:      TMQTTAckPacket;
  LSessData: TMQTTSessionData;
  LIsNew:    Boolean;
begin
  if not ASession.Connected then Exit;
  if not TMQTTTopicTree.IsValidName(APacket.Topic) then
  begin
    ACtx.Connection.Disconnect;
    Exit;
  end;

  case APacket.QoS of
    qos0:
      begin
        if APacket.Retain then
          FTopicTree.SetRetained(APacket.Topic, APacket.Payload);
        Deliver(APacket.Topic, ASession.ClientID, APacket.Payload, qos0, APacket.Retain);
      end;

    qos1:
      begin
        if APacket.Retain then
          FTopicTree.SetRetained(APacket.Topic, APacket.Payload);
        Deliver(APacket.Topic, ASession.ClientID, APacket.Payload, qos1, APacket.Retain);
        LAck := TMQTTAckPacket.Create(ptPuback, APacket.PacketID);
        try
          LAck.Version := ASession.Version;
          ASession.SendPacket(LAck);
        finally
          LAck.Free;
        end;
      end;

    qos2:
      begin
        // Dedup: if DUP=1 and we already processed this PacketID, skip delivery
        LSessData := FSessionStore.GetExisting(ASession.ClientID);
        if Assigned(LSessData) then
          LIsNew := LSessData.TrackQoS2In(APacket.PacketID)
        else
          LIsNew := True; // no persistent session — always deliver

        if LIsNew then
        begin
          if APacket.Retain then
            FTopicTree.SetRetained(APacket.Topic, APacket.Payload);
          Deliver(APacket.Topic, ASession.ClientID, APacket.Payload, qos2, APacket.Retain);
        end;

        LAck := TMQTTAckPacket.Create(ptPubrec, APacket.PacketID);
        try
          LAck.Version := ASession.Version;
          ASession.SendPacket(LAck);
        finally
          LAck.Free;
        end;
      end;
  end;

  DoLog(Format('[%s] PUBLISH %s qos=%d %d bytes',
    [ASession.ClientID, APacket.Topic, Byte(APacket.QoS), Length(APacket.Payload)]));

  if Assigned(FOnMessage) then
    FOnMessage(ASession.ClientID, APacket.Topic, APacket.Payload, APacket.QoS);
end;

procedure TMQTTBroker.HandleSubscribe(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTSubscribePacket);
var
  I:         Integer;
  LSub:      TMQTTSubscription;
  LCodes:    TArray<TMQTTReasonCode>;
  LSuback:   TMQTTSubackPacket;
  LRetained: TList<TPair<string, TBytes>>;
  LPair:     TPair<string, TBytes>;
  LPub:      TMQTTPublishPacket;
  LSessData: TMQTTSessionData;
  LIsNew:    TArray<Boolean>;
begin
  LSessData := FSessionStore.GetExisting(ASession.ClientID);

  // First pass: subscribe and compute per-subscription "is new" flag
  LCodes := [];
  SetLength(LIsNew, Length(APacket.Subscriptions));
  for I := 0 to High(APacket.Subscriptions) do
  begin
    LSub := APacket.Subscriptions[I];
    if TMQTTTopicTree.IsValidFilter(LSub.Topic) then
    begin
      LIsNew[I] := not FTopicTree.IsSubscribed(LSub.Topic, ASession.ClientID);
      FTopicTree.Subscribe(ASession.ClientID, LSub);
      if Assigned(LSessData) then
        LSessData.AddSubscription(LSub);
      LCodes := LCodes + [Byte(LSub.QoS)];
      DoLog(Format('[%s] SUBSCRIBE %s qos=%d', [ASession.ClientID, LSub.Topic, Byte(LSub.QoS)]));
      if Assigned(FOnSubscribe) then
        FOnSubscribe(ASession.ClientID, LSub.Topic, LSub.QoS);
    end else
    begin
      LIsNew[I] := False;
      LCodes    := LCodes + [MQTT_RC_TOPIC_NAME_INVALID];
    end;
  end;

  LSuback := TMQTTSubackPacket.Create;
  try
    LSuback.PacketID    := APacket.PacketID;
    LSuback.Version     := ASession.Version;
    LSuback.ReasonCodes := LCodes;
    ASession.SendPacket(LSuback);
  finally
    LSuback.Free;
  end;

  // Second pass: send retained messages respecting RetainHandling option
  LRetained := TList<TPair<string, TBytes>>.Create;
  try
    for I := 0 to High(APacket.Subscriptions) do
    begin
      LSub := APacket.Subscriptions[I];
      if not TMQTTTopicTree.IsValidFilter(LSub.Topic) then Continue;

      // RetainHandling: 0=always, 1=only if new sub, 2=never
      if LSub.RetainHandling = 2 then Continue;
      if (LSub.RetainHandling = 1) and not LIsNew[I] then Continue;

      LRetained.Clear;
      FTopicTree.GetRetainedFor(LSub.Topic, LRetained);
      for LPair in LRetained do
      begin
        LPub := TMQTTPublishPacket.Create;
        try
          LPub.Topic   := LPair.Key;
          LPub.Payload := LPair.Value;
          LPub.QoS     := LSub.QoS;
          LPub.Retain  := True;
          LPub.Version := ASession.Version;
          if LSub.QoS in [qos1, qos2] then
            LPub.PacketID := ASession.NextPacketID;
          ASession.SendPacket(LPub);
        finally
          LPub.Free;
        end;
      end;
    end;
  finally
    LRetained.Free;
  end;
end;

procedure TMQTTBroker.HandleUnsubscribe(ACtx: TIdContext; ASession: TMQTTClientSession; APacket: TMQTTUnsubscribePacket);
var
  LTopic:    string;
  LUnsuback: TMQTTUnsubackPacket;
  LSessData: TMQTTSessionData;
begin
  LSessData := FSessionStore.GetExisting(ASession.ClientID);
  for LTopic in APacket.Topics do
  begin
    FTopicTree.Unsubscribe(LTopic, ASession.ClientID);
    if Assigned(LSessData) then
      LSessData.RemoveSubscription(LTopic);
    DoLog(Format('[%s] UNSUBSCRIBE %s', [ASession.ClientID, LTopic]));
  end;

  LUnsuback := TMQTTUnsubackPacket.Create;
  try
    LUnsuback.PacketID := APacket.PacketID;
    LUnsuback.Version  := ASession.Version;
    ASession.SendPacket(LUnsuback);
  finally
    LUnsuback.Free;
  end;
end;

procedure TMQTTBroker.HandleAck(ASession: TMQTTClientSession; APacket: TMQTTAckPacket);
var
  LResp:     TMQTTAckPacket;
  LSessData: TMQTTSessionData;
begin
  case APacket.PacketType of
    // Outbound QoS 2 (broker -> subscriber): subscriber sent PUBREC, we reply PUBREL
    ptPubrec:
      begin
        LResp := TMQTTAckPacket.Create(ptPubrel, APacket.PacketID);
        try
          LResp.Version := ASession.Version;
          ASession.SendPacket(LResp);
        finally
          LResp.Free;
        end;
      end;

    // Inbound QoS 2 (publisher -> broker): publisher sent PUBREL, we reply PUBCOMP
    ptPubrel:
      begin
        // Release the PID from QoS2 tracking now that the flow is complete
        LSessData := FSessionStore.GetExisting(ASession.ClientID);
        if Assigned(LSessData) then
          LSessData.ReleaseQoS2In(APacket.PacketID);

        LResp := TMQTTAckPacket.Create(ptPubcomp, APacket.PacketID);
        try
          LResp.Version := ASession.Version;
          ASession.SendPacket(LResp);
        finally
          LResp.Free;
        end;
      end;

    // ptPuback (QoS1 ack from subscriber) and ptPubcomp (QoS2 final): flow complete
  end;
end;

procedure TMQTTBroker.HandlePingReq(ASession: TMQTTClientSession);
var
  LPing: TMQTTPingPacket;
begin
  LPing := TMQTTPingPacket.Create(ptPingresp);
  try
    ASession.SendPacket(LPing);
  finally
    LPing.Free;
  end;
  DoLog(Format('[%s] PING', [ASession.ClientID]));
end;

procedure TMQTTBroker.DeliverToSession(ASession: TMQTTClientSession; const ATopic: string;
                                        const APayload: TBytes; AQoS: TMQTTQoS;
                                        ARetain, ADup: Boolean);
var
  LPub: TMQTTPublishPacket;
begin
  LPub := TMQTTPublishPacket.Create;
  try
    LPub.Topic     := ATopic;
    LPub.Payload   := APayload;
    LPub.QoS       := AQoS;
    LPub.Retain    := ARetain;
    LPub.Duplicate := ADup;
    LPub.Version   := ASession.Version;
    if AQoS in [qos1, qos2] then
      LPub.PacketID := ASession.NextPacketID;
    try
      ASession.SendPacket(LPub);
    except
      // Ignore — connection may have just closed
    end;
  finally
    LPub.Free;
  end;
end;

procedure TMQTTBroker.Deliver(const ATopic, APublisherID: string; const APayload: TBytes;
                               AQoS: TMQTTQoS; ARetain: Boolean);
begin
  FTopicTree.Publish(ATopic,
    procedure(const ASub: TMQTTSubscriber)
    var
      LSession:   TMQTTClientSession;
      LEffective: TMQTTQoS;
      LSessData:  TMQTTSessionData;
      LMsg:       TMQTTPendingMsg;
      LRetain:    Boolean;
    begin
      // NoLocal: don't deliver to the client that published this message
      if ASub.NoLocal and (ASub.ClientID = APublisherID) then Exit;

      LEffective := TMQTTQoS(Min(Byte(AQoS), Byte(ASub.QoS)));
      // RetainAsPublished: preserve original retain flag; default strips it
      LRetain    := ASub.RetainAsPublished and ARetain;

      LSession := GetSessionByID(ASub.ClientID);
      if (LSession <> nil) and LSession.Connected then
        DeliverToSession(LSession, ATopic, APayload, LEffective, LRetain, False)
      else if LEffective > qos0 then
      begin
        // Queue for offline persistent session (QoS0 messages are never queued)
        LSessData := FSessionStore.GetExisting(ASub.ClientID);
        if Assigned(LSessData) then
        begin
          LMsg.Topic     := ATopic;
          LMsg.Payload   := APayload;
          LMsg.QoS       := LEffective;
          LMsg.Retain    := LRetain;
          LMsg.PacketID  := 0;
          LMsg.DupCount  := 0;
          LMsg.Timestamp := Now;
          LSessData.Enqueue(LMsg);
        end;
      end;
    end);
end;

end.
