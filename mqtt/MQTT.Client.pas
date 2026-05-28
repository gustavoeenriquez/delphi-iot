unit MQTT.Client;

interface

uses
  System.SysUtils, System.Classes, System.DateUtils,
  System.Generics.Collections, System.SyncObjs, System.Math,
  IdTCPClient, IdGlobal, IdException,
  MQTT.Types, MQTT.Packets;

type
  TMQTTClient = class;

  TOnMQTTConnect    = reference to procedure(ASessionPresent: Boolean);
  TOnMQTTDisconnect = reference to procedure(const AReason: string);
  TOnMQTTMessage    = reference to procedure(const ATopic: string;
                        const APayload: TBytes; AQoS: TMQTTQoS; ARetain: Boolean);
  TOnMQTTPublished  = reference to procedure(APacketID: Word);
  TOnMQTTLog        = reference to procedure(const AMsg: string);

  TMQTTReaderThread = class(TThread)
  private
    FClient: TMQTTClient;
  protected
    procedure Execute; override;
  public
    constructor Create(AClient: TMQTTClient);
  end;

  TMQTTClient = class
  private
    FTCPClient:        TIdTCPClient;
    FReaderThread:     TMQTTReaderThread;
    FVersion:          TMQTTVersion;
    FConnected:        Boolean;
    FKeepAlive:        Word;
    FLastActivity:     TDateTime;
    FIDCounter:        Word;
    FWriteLock:        TCriticalSection;
    FIDLock:           TCriticalSection;
    FInflightLock:     TCriticalSection;
    FInflight:         TDictionary<Word, TMQTTPendingMsg>;
    FSessionPresent:   Boolean;
    FOnConnect:        TOnMQTTConnect;
    FOnDisconnect:     TOnMQTTDisconnect;
    FOnMessage:        TOnMQTTMessage;
    FOnPublished:      TOnMQTTPublished;
    FOnLog:            TOnMQTTLog;
    // Auto-reconnect state
    FAutoReconnect:    Boolean;
    FReconnectDelay:   Integer;  // initial retry delay in ms
    FReconnectMaxDelay:Integer;  // max retry delay in ms (exponential backoff cap)
    FUserDisconnected: Boolean;  // True when user explicitly called Disconnect
    FShuttingDown:     Boolean;  // True during Destroy
    FReconnecting:     Boolean;  // True while a reconnect thread is active
    FReconnectThread:  TThread;  // tracked so Destroy can WaitFor it
    FLastHost:         string;
    FLastPort:         Integer;
    FLastOptions:      TMQTTConnectOptions;
    function  NextPacketID: Word;
    procedure DoLog(const AMsg: string);
    procedure SendPacket(APacket: TMQTTPacket);
    procedure TrackInflight(APktID: Word; const ATopic: string; const APayload: TBytes;
                            AQoS: TMQTTQoS; ARetain: Boolean);
    procedure ClearInflight(APktID: Word);
    procedure HandlePacket(APacket: TMQTTPacket);
    procedure HandleConnack(APacket: TMQTTConnackPacket);
    procedure HandlePublish(APacket: TMQTTPublishPacket);
    procedure HandleAck(APacket: TMQTTAckPacket);
    procedure HandlePingResp;
    procedure HandleDisconnect(APacket: TMQTTDisconnectPacket);
    procedure ReaderLoop;
    procedure DoStartReconnect;
  public
    constructor Create;
    destructor Destroy; override;

    // Connects and waits for CONNACK (blocking, raises on error)
    procedure Connect(const AHost: string; APort: Integer;
                      const AOptions: TMQTTConnectOptions);
    // Graceful disconnect (also cancels any pending auto-reconnect)
    procedure Disconnect;
    // Publish a message; returns PacketID (0 for QoS 0)
    function  Publish(const ATopic: string; const APayload: TBytes;
                      AQoS: TMQTTQoS = qos0; ARetain: Boolean = False): Word;
    // Convenience: string payload
    function  PublishString(const ATopic, APayload: string;
                            AQoS: TMQTTQoS = qos0; ARetain: Boolean = False): Word;
    // Subscribe with a single QoS for all topics
    function  Subscribe(const ATopics: array of string; AQoS: TMQTTQoS = qos0): Word;
    // Subscribe with full MQTT 5.0 options per topic
    function  SubscribeEx(const ASubs: array of TMQTTSubscription): Word;
    // Unsubscribe
    function  Unsubscribe(const ATopics: array of string): Word;

    property Connected:         Boolean      read FConnected;
    property SessionPresent:    Boolean      read FSessionPresent;
    // Auto-reconnect: when True, unexpected disconnects trigger exponential-backoff retries
    property AutoReconnect:     Boolean      read FAutoReconnect     write FAutoReconnect;
    property ReconnectDelay:    Integer      read FReconnectDelay    write FReconnectDelay;
    property ReconnectMaxDelay: Integer      read FReconnectMaxDelay write FReconnectMaxDelay;
    property OnConnect:         TOnMQTTConnect    read FOnConnect    write FOnConnect;
    property OnDisconnect:      TOnMQTTDisconnect read FOnDisconnect write FOnDisconnect;
    property OnMessage:         TOnMQTTMessage    read FOnMessage    write FOnMessage;
    property OnPublished:       TOnMQTTPublished  read FOnPublished  write FOnPublished;
    property OnLog:             TOnMQTTLog        read FOnLog        write FOnLog;
  end;

implementation

uses
  IdIOHandler;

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
  if LRLLen > 0 then Move(LRL[0], Result[1], LRLLen);
  if LRemain > 0 then
  begin
    AHandler.ReadBytes(LBody, LRemain, False);
    Move(LBody[0], Result[1 + LRLLen], LRemain);
  end;
end;

{ TMQTTReaderThread }

constructor TMQTTReaderThread.Create(AClient: TMQTTClient);
begin
  inherited Create(True);
  FClient         := AClient;
  FreeOnTerminate := False;
end;

procedure TMQTTReaderThread.Execute;
begin
  FClient.ReaderLoop;
end;

{ TMQTTClient }

constructor TMQTTClient.Create;
begin
  inherited;
  FTCPClient       := TIdTCPClient.Create(nil);
  FWriteLock       := TCriticalSection.Create;
  FIDLock          := TCriticalSection.Create;
  FInflightLock    := TCriticalSection.Create;
  FInflight        := TDictionary<Word, TMQTTPendingMsg>.Create;
  FConnected       := False;
  FIDCounter       := 0;
  FVersion         := mqttv311;
  FKeepAlive       := 60;
  FLastActivity    := Now;
  FAutoReconnect   := False;
  FReconnectDelay  := 3000;
  FReconnectMaxDelay := 60000;
  FUserDisconnected  := False;
  FShuttingDown      := False;
  FReconnecting      := False;
end;

destructor TMQTTClient.Destroy;
begin
  FShuttingDown     := True;
  FUserDisconnected := True;
  // Wait for any active reconnect thread to see the shutdown flags and exit
  if Assigned(FReconnectThread) then
  begin
    FReconnectThread.WaitFor;
    FreeAndNil(FReconnectThread);
  end;
  if FConnected then
    Disconnect;
  FInflight.Free;
  FInflightLock.Free;
  FIDLock.Free;
  FWriteLock.Free;
  FTCPClient.Free;
  inherited;
end;

function TMQTTClient.NextPacketID: Word;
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

procedure TMQTTClient.DoLog(const AMsg: string);
begin
  if Assigned(FOnLog) then
    FOnLog('[' + FormatDateTime('hh:nn:ss', Now) + '] ' + AMsg);
end;

procedure TMQTTClient.SendPacket(APacket: TMQTTPacket);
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
    FTCPClient.IOHandler.Write(TIdBytes(LBytes));
    FLastActivity := Now;
  finally
    FWriteLock.Leave;
  end;
end;

procedure TMQTTClient.TrackInflight(APktID: Word; const ATopic: string;
                                     const APayload: TBytes; AQoS: TMQTTQoS; ARetain: Boolean);
var
  LMsg: TMQTTPendingMsg;
begin
  LMsg.Topic     := ATopic;
  LMsg.Payload   := APayload;
  LMsg.QoS       := AQoS;
  LMsg.Retain    := ARetain;
  LMsg.PacketID  := APktID;
  LMsg.DupCount  := 0;
  LMsg.Timestamp := Now;
  FInflightLock.Enter;
  try
    FInflight.AddOrSetValue(APktID, LMsg);
  finally
    FInflightLock.Leave;
  end;
end;

procedure TMQTTClient.ClearInflight(APktID: Word);
begin
  FInflightLock.Enter;
  try
    FInflight.Remove(APktID);
  finally
    FInflightLock.Leave;
  end;
end;

procedure TMQTTClient.Connect(const AHost: string; APort: Integer;
                               const AOptions: TMQTTConnectOptions);
var
  LPkt:    TMQTTConnectPacket;
  LRaw:    TBytes;
  LStream: TBytesStream;
  LPacket: TMQTTPacket;
begin
  // Save params for auto-reconnect
  FLastHost         := AHost;
  FLastPort         := APort;
  FLastOptions      := AOptions;
  FUserDisconnected := False;

  FVersion   := AOptions.Version;
  FKeepAlive := AOptions.KeepAlive;

  // Clean up reader thread from a previous (dropped) connection
  if Assigned(FReaderThread) then
  begin
    if not FReaderThread.Finished then
      FReaderThread.WaitFor;
    FreeAndNil(FReaderThread);
  end;

  // Reset TCP client if still connected from previous session
  if FTCPClient.Connected then
    FTCPClient.Disconnect;

  FTCPClient.Host           := AHost;
  FTCPClient.Port           := APort;
  FTCPClient.ConnectTimeout := 10000;
  FTCPClient.ReadTimeout    := 10000;
  FTCPClient.Connect;

  LPkt := TMQTTConnectPacket.Create;
  try
    LPkt.Options := AOptions;
    SendPacket(LPkt);
  finally
    LPkt.Free;
  end;

  DoLog(Format('CONNECT sent to %s:%d', [AHost, APort]));

  // Read CONNACK synchronously before starting the reader thread
  LRaw    := ReadRawMQTTPacket(FTCPClient.IOHandler);
  LStream := TBytesStream.Create(LRaw);
  try
    LPacket := TMQTTCodec.ReadPacket(LStream, FVersion);
  finally
    LStream.Free;
  end;

  try
    if LPacket = nil then
      raise EMQTTConnectionError.Create('No response from broker');
    if LPacket.PacketType <> ptConnack then
      raise EMQTTConnectionError.Create('Expected CONNACK, got ' + IntToStr(Byte(LPacket.PacketType)));

    var LConnack := TMQTTConnackPacket(LPacket);
    if LConnack.ReasonCode <> MQTT_RC_SUCCESS then
      raise EMQTTConnectionError.CreateFmt('Broker refused connection (rc=%d)', [LConnack.ReasonCode]);

    FConnected      := True;
    FSessionPresent := LConnack.SessionPresent;
    FLastActivity   := Now;

    DoLog(Format('Connected (session_present=%s)', [BoolToStr(FSessionPresent, True)]));

    FReaderThread := TMQTTReaderThread.Create(Self);
    FReaderThread.Start;

    if Assigned(FOnConnect) then
      FOnConnect(FSessionPresent);
  finally
    LPacket.Free;
  end;
end;

procedure TMQTTClient.Disconnect;
var
  LPkt: TMQTTDisconnectPacket;
begin
  FUserDisconnected := True; // prevent auto-reconnect triggering
  if not FConnected then Exit;
  FConnected := False;

  LPkt := TMQTTDisconnectPacket.Create;
  try
    LPkt.Version := FVersion;
    try
      SendPacket(LPkt);
    except
    end;
  finally
    LPkt.Free;
  end;

  FTCPClient.Disconnect;

  if Assigned(FReaderThread) then
  begin
    FReaderThread.Terminate;
    FReaderThread.WaitFor;
    FreeAndNil(FReaderThread);
  end;

  DoLog('Disconnected');
end;

procedure TMQTTClient.DoStartReconnect;
var
  LHost:    string;
  LPort:    Integer;
  LOptions: TMQTTConnectOptions;
  LDelay:   Integer;
begin
  // Prevent starting multiple reconnect threads
  FIDLock.Enter;
  try
    if FReconnecting then Exit;
    // Free previous finished thread before creating a new one
    if Assigned(FReconnectThread) and FReconnectThread.Finished then
      FreeAndNil(FReconnectThread);
    FReconnecting := True;
  finally
    FIDLock.Leave;
  end;

  LHost    := FLastHost;
  LPort    := FLastPort;
  LOptions := FLastOptions;
  LDelay   := FReconnectDelay;

  DoLog(Format('Auto-reconnect: first attempt in %dms', [LDelay]));

  FReconnectThread := TThread.CreateAnonymousThread(procedure
    var
      LCurDelay: Integer;
      LWaited:   Integer;
      LSlice:    Integer;
    begin
      LCurDelay := LDelay;
      try
        while not FShuttingDown and not FUserDisconnected do
        begin
          // Sleep in 200ms slices so we can respond quickly to shutdown/disconnect
          LWaited := 0;
          while (LWaited < LCurDelay) and not FShuttingDown and not FUserDisconnected do
          begin
            LSlice := Min(200, LCurDelay - LWaited);
            Sleep(LSlice);
            Inc(LWaited, LSlice);
          end;
          if FShuttingDown or FUserDisconnected then Break;

          DoLog(Format('Reconnecting to %s:%d...', [LHost, LPort]));
          try
            Connect(LHost, LPort, LOptions);
            Break; // success — reader thread is now running
          except
            on E: Exception do
              if not FShuttingDown and not FUserDisconnected then
              begin
                DoLog('Reconnect failed: ' + E.Message);
                LCurDelay := Min(LCurDelay * 2, FReconnectMaxDelay);
                DoLog(Format('Next retry in %dms', [LCurDelay]));
              end;
          end;
        end;
      finally
        FReconnecting := False;
      end;
    end);
  FReconnectThread.FreeOnTerminate := False;
  FReconnectThread.Start;
end;

function TMQTTClient.Publish(const ATopic: string; const APayload: TBytes;
                              AQoS: TMQTTQoS; ARetain: Boolean): Word;
var
  LPkt: TMQTTPublishPacket;
begin
  Result := 0;
  LPkt   := TMQTTPublishPacket.Create;
  try
    LPkt.Topic   := ATopic;
    LPkt.Payload := APayload;
    LPkt.QoS     := AQoS;
    LPkt.Retain  := ARetain;
    LPkt.Version := FVersion;
    if AQoS in [qos1, qos2] then
    begin
      Result        := NextPacketID;
      LPkt.PacketID := Result;
      TrackInflight(Result, ATopic, APayload, AQoS, ARetain);
    end;
    SendPacket(LPkt);
  finally
    LPkt.Free;
  end;
  DoLog(Format('PUBLISH %s qos=%d %d bytes', [ATopic, Byte(AQoS), Length(APayload)]));
end;

function TMQTTClient.PublishString(const ATopic, APayload: string;
                                    AQoS: TMQTTQoS; ARetain: Boolean): Word;
begin
  Result := Publish(ATopic, TEncoding.UTF8.GetBytes(APayload), AQoS, ARetain);
end;

function TMQTTClient.Subscribe(const ATopics: array of string; AQoS: TMQTTQoS): Word;
var
  LSubs: TArray<TMQTTSubscription>;
  I:     Integer;
  LSub:  TMQTTSubscription;
begin
  SetLength(LSubs, Length(ATopics));
  for I := 0 to High(ATopics) do
  begin
    LSub       := Default(TMQTTSubscription);
    LSub.Topic := ATopics[I];
    LSub.QoS   := AQoS;
    LSubs[I]   := LSub;
  end;
  Result := SubscribeEx(LSubs);
end;

function TMQTTClient.SubscribeEx(const ASubs: array of TMQTTSubscription): Word;
var
  LPkt: TMQTTSubscribePacket;
  LSub: TMQTTSubscription;
begin
  Result := NextPacketID;
  LPkt   := TMQTTSubscribePacket.Create;
  try
    LPkt.PacketID := Result;
    LPkt.Version  := FVersion;
    for LSub in ASubs do
    begin
      LPkt.Subscriptions := LPkt.Subscriptions + [LSub];
      DoLog(Format('SUBSCRIBE %s qos=%d', [LSub.Topic, Byte(LSub.QoS)]));
    end;
    SendPacket(LPkt);
  finally
    LPkt.Free;
  end;
end;

function TMQTTClient.Unsubscribe(const ATopics: array of string): Word;
var
  LPkt: TMQTTUnsubscribePacket;
  I:    Integer;
begin
  Result := NextPacketID;
  LPkt   := TMQTTUnsubscribePacket.Create;
  try
    LPkt.PacketID := Result;
    LPkt.Version  := FVersion;
    for I := 0 to High(ATopics) do
    begin
      LPkt.Topics := LPkt.Topics + [ATopics[I]];
      DoLog(Format('UNSUBSCRIBE %s', [ATopics[I]]));
    end;
    SendPacket(LPkt);
  finally
    LPkt.Free;
  end;
end;

{ Reader loop }

procedure TMQTTClient.ReaderLoop;
var
  LRaw:    TBytes;
  LStream: TBytesStream;
  LPacket: TMQTTPacket;
  LPing:   TMQTTPingPacket;
begin
  while not FReaderThread.Terminated and FConnected do
  try
    FTCPClient.IOHandler.CheckForDataOnSource(100);

    if FTCPClient.IOHandler.InputBufferIsEmpty then
    begin
      if FConnected and (FKeepAlive > 0) then
        if SecondsBetween(Now, FLastActivity) >= FKeepAlive then
        begin
          DoLog('Sending PINGREQ');
          LPing := TMQTTPingPacket.Create(ptPingreq);
          try
            SendPacket(LPing);
          finally
            LPing.Free;
          end;
        end;
      Continue;
    end;

    LRaw    := ReadRawMQTTPacket(FTCPClient.IOHandler);
    LStream := TBytesStream.Create(LRaw);
    try
      LPacket := TMQTTCodec.ReadPacket(LStream, FVersion);
    finally
      LStream.Free;
    end;
    FLastActivity := Now;
    if LPacket <> nil then
    try
      HandlePacket(LPacket);
    finally
      LPacket.Free;
    end;
  except
    on E: EIdConnClosedGracefully do
    begin
      FConnected := False;
      DoLog('Connection closed by broker');
      if Assigned(FOnDisconnect) then
        FOnDisconnect('Connection closed by broker');
      if FAutoReconnect and not FUserDisconnected and not FShuttingDown then
        DoStartReconnect;
      Break;
    end;
    on E: Exception do
    begin
      if FConnected and not FReaderThread.Terminated then
      begin
        FConnected := False;
        DoLog('Reader error: ' + E.Message);
        if Assigned(FOnDisconnect) then
          FOnDisconnect(E.Message);
        if FAutoReconnect and not FUserDisconnected and not FShuttingDown then
          DoStartReconnect;
      end;
      Break;
    end;
  end;
end;

procedure TMQTTClient.HandlePacket(APacket: TMQTTPacket);
begin
  case APacket.PacketType of
    ptConnack:    HandleConnack(TMQTTConnackPacket(APacket));
    ptPublish:    HandlePublish(TMQTTPublishPacket(APacket));
    ptPuback, ptPubrec, ptPubrel, ptPubcomp:
                  HandleAck(TMQTTAckPacket(APacket));
    ptPingresp:   HandlePingResp;
    ptDisconnect: HandleDisconnect(TMQTTDisconnectPacket(APacket));
  end;
end;

procedure TMQTTClient.HandleConnack(APacket: TMQTTConnackPacket);
begin
  DoLog(Format('CONNACK rc=%d session_present=%s',
    [APacket.ReasonCode, BoolToStr(APacket.SessionPresent, True)]));
end;

procedure TMQTTClient.HandlePublish(APacket: TMQTTPublishPacket);
var
  LAck: TMQTTAckPacket;
begin
  DoLog(Format('PUBLISH %s qos=%d %d bytes',
    [APacket.Topic, Byte(APacket.QoS), Length(APacket.Payload)]));

  case APacket.QoS of
    qos1:
      begin
        LAck := TMQTTAckPacket.Create(ptPuback, APacket.PacketID);
        try
          LAck.Version := FVersion;
          SendPacket(LAck);
        finally
          LAck.Free;
        end;
      end;
    qos2:
      begin
        LAck := TMQTTAckPacket.Create(ptPubrec, APacket.PacketID);
        try
          LAck.Version := FVersion;
          SendPacket(LAck);
        finally
          LAck.Free;
        end;
      end;
  end;

  if Assigned(FOnMessage) then
    FOnMessage(APacket.Topic, APacket.Payload, APacket.QoS, APacket.Retain);
end;

procedure TMQTTClient.HandleAck(APacket: TMQTTAckPacket);
var
  LAck: TMQTTAckPacket;
begin
  case APacket.PacketType of
    ptPuback:
      begin
        DoLog(Format('PUBACK pkt=%d', [APacket.PacketID]));
        ClearInflight(APacket.PacketID);
        if Assigned(FOnPublished) then
          FOnPublished(APacket.PacketID);
      end;
    ptPubrec:
      begin
        ClearInflight(APacket.PacketID);
        LAck := TMQTTAckPacket.Create(ptPubrel, APacket.PacketID);
        try
          LAck.Version := FVersion;
          SendPacket(LAck);
        finally
          LAck.Free;
        end;
      end;
    ptPubcomp:
      begin
        DoLog(Format('PUBCOMP pkt=%d', [APacket.PacketID]));
        if Assigned(FOnPublished) then
          FOnPublished(APacket.PacketID);
      end;
    ptPubrel:
      begin
        LAck := TMQTTAckPacket.Create(ptPubcomp, APacket.PacketID);
        try
          LAck.Version := FVersion;
          SendPacket(LAck);
        finally
          LAck.Free;
        end;
      end;
  end;
end;

procedure TMQTTClient.HandlePingResp;
begin
  DoLog('PINGRESP received');
  FLastActivity := Now;
end;

procedure TMQTTClient.HandleDisconnect(APacket: TMQTTDisconnectPacket);
begin
  FConnected := False;
  DoLog(Format('DISCONNECT from broker (rc=%d)', [APacket.ReasonCode]));
  if Assigned(FOnDisconnect) then
    FOnDisconnect(Format('Broker disconnected (rc=%d)', [APacket.ReasonCode]));
  if FAutoReconnect and not FUserDisconnected and not FShuttingDown then
    DoStartReconnect;
end;

end.
