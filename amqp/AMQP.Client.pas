unit AMQP.Client;

(*
  TAMQPClient — AMQP 1.0 client.
  Connect > Open > Begin_ > AttachSender/Receiver > Send > Detach > End_ > Close > Disconnect
*)

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs,
  System.Generics.Collections,
  IdTCPClient, IdGlobal,
  AMQP.Types, AMQP.Frames;

type
  TAMQPMessageProc = reference to procedure(AHandle: Cardinal; const APayload: TBytes);

  TAMQPClient = class
  private
    FTcp:          TIdTCPClient;
    FReaderThread: TThread;
    FSendLock:     TCriticalSection;
    FStateLock:    TCriticalSection;

    FRecvOpen:    TAMQPOpen;
    FRecvBegin:   TAMQPBegin;
    FRecvAttach:  TAMQPAttach;
    FRecvDisp:    TAMQPDisposition;
    FRecvDetach:  TAMQPDetach;

    FEvtOpen:    TEvent;
    FEvtBegin:   TEvent;
    FEvtAttach:  TEvent;
    FEvtDisp:    TEvent;
    FEvtDetach:  TEvent;
    FEvtEnd:     TEvent;
    FEvtClose:   TEvent;
    FEvtSaslOut: TEvent;

    FNextDeliveryID: Cardinal;
    FChannel:        Word;
    FOnMessage:      TAMQPMessageProc;

    procedure SendRaw(const B: TBytes);
    procedure DispatchFrame(const AFrame: TAMQPFrame);
    procedure HandleTransfer(const AFrame: TAMQPFrame);
    function  WaitFor(AEvent: TEvent; ATimeoutMs: Integer = 3000): Boolean;

  public
    constructor Create;
    destructor  Destroy; override;

    procedure Connect(const AHost: string; APort: Integer = 5672;
                      const ASaslMech: string = '';
                      const AUser: string = ''; const APass: string = '');
    procedure Open(const AContainerID: string; const AHostname: string = '';
                   AMaxFrame: Cardinal = 65536; AIdleTimeout: Cardinal = 0);
    procedure Begin_;
    function  AttachSender(const ATarget: string; AHandle: Cardinal = 0): Boolean;
    function  AttachReceiver(const ASource: string; AHandle: Cardinal = 1;
                             ACredit: Cardinal = 100): Boolean;
    function  Send(AHandle: Cardinal; const APayload: TBytes;
                   ASettled: Boolean = True): Boolean;
    procedure Detach(AHandle: Cardinal; AClosed: Boolean = True);
    procedure End_;
    procedure Close;
    procedure Disconnect;

    property OnMessage: TAMQPMessageProc read FOnMessage write FOnMessage;
    property LastOpen:  TAMQPOpen  read FRecvOpen;
    property LastBegin: TAMQPBegin read FRecvBegin;
  end;

implementation

// ── Reader thread ──────────────────────────────────────────────────────────

type
  TReaderThread = class(TThread)
  private
    FClient: TAMQPClient;
  public
    constructor Create(AClient: TAMQPClient);
    procedure Execute; override;
  end;

constructor TReaderThread.Create(AClient: TAMQPClient);
begin
  inherited Create(False);
  FClient          := AClient;
  FreeOnTerminate  := False;
end;

procedure TReaderThread.Execute;
var
  LHdr:  TIdBytes;
  LRest: TIdBytes;
  LAll:  TBytes;
  LSize: Cardinal;
  O:     Integer;
  LFrame: TAMQPFrame;
begin
  try
    while not Terminated do begin
      FClient.FTcp.IOHandler.ReadBytes(LHdr, 4, False);
      LSize := (Cardinal(LHdr[0]) shl 24) or (Cardinal(LHdr[1]) shl 16) or
               (Cardinal(LHdr[2]) shl 8) or LHdr[3];
      if LSize < 8 then Continue;
      FClient.FTcp.IOHandler.ReadBytes(LRest, Integer(LSize) - 4, False);
      SetLength(LAll, LSize);
      Move(LHdr[0], LAll[0], 4);
      if LSize > 4 then Move(LRest[0], LAll[4], LSize - 4);
      O := 0;
      LFrame := DecodeFrame(LAll, O);
      FClient.DispatchFrame(LFrame);
    end;
  except
  end;
end;

// ── TAMQPClient ────────────────────────────────────────────────────────────

constructor TAMQPClient.Create;
begin
  inherited Create;
  FTcp       := TIdTCPClient.Create(nil);
  FSendLock  := TCriticalSection.Create;
  FStateLock := TCriticalSection.Create;
  FEvtOpen    := TEvent.Create(nil, False, False, '');
  FEvtBegin   := TEvent.Create(nil, False, False, '');
  FEvtAttach  := TEvent.Create(nil, False, False, '');
  FEvtDisp    := TEvent.Create(nil, False, False, '');
  FEvtDetach  := TEvent.Create(nil, False, False, '');
  FEvtEnd     := TEvent.Create(nil, False, False, '');
  FEvtClose   := TEvent.Create(nil, False, False, '');
  FEvtSaslOut := TEvent.Create(nil, False, False, '');
  FChannel    := 0;
end;

destructor TAMQPClient.Destroy;
begin
  Disconnect;
  FTcp.Free;
  FSendLock.Free;  FStateLock.Free;
  FEvtOpen.Free;   FEvtBegin.Free;  FEvtAttach.Free;
  FEvtDisp.Free;   FEvtDetach.Free;
  FEvtEnd.Free;    FEvtClose.Free;  FEvtSaslOut.Free;
  inherited;
end;

procedure TAMQPClient.SendRaw(const B: TBytes);
var LId: TIdBytes;
begin
  if Length(B) = 0 then Exit;
  SetLength(LId, Length(B));
  Move(B[0], LId[0], Length(B));
  FSendLock.Enter;
  try
    FTcp.IOHandler.Write(LId);
  finally
    FSendLock.Leave;
  end;
end;

function TAMQPClient.WaitFor(AEvent: TEvent; ATimeoutMs: Integer): Boolean;
begin
  Result := AEvent.WaitFor(ATimeoutMs) = wrSignaled;
end;

procedure TAMQPClient.DispatchFrame(const AFrame: TAMQPFrame);
var LCode: UInt64;
begin
  if AFrame.FrameType = AMQP_FRAME_SASL then begin
    LCode := GetPerfCode(AFrame.Payload);
    if LCode = AMQP_SASL_OUTCOME then FEvtSaslOut.SetEvent;
    Exit;
  end;
  if Length(AFrame.Payload) = 0 then Exit; // heartbeat

  LCode := GetPerfCode(AFrame.Payload);
  case LCode of
    AMQP_PERF_OPEN: begin
      FStateLock.Enter;
      try FRecvOpen := DecodeOpen(AFrame.Payload);
      finally FStateLock.Leave; end;
      FEvtOpen.SetEvent;
    end;
    AMQP_PERF_BEGIN: begin
      FStateLock.Enter;
      try FRecvBegin := DecodeBegin(AFrame.Payload);
      finally FStateLock.Leave; end;
      FEvtBegin.SetEvent;
    end;
    AMQP_PERF_ATTACH: begin
      FStateLock.Enter;
      try FRecvAttach := DecodeAttach(AFrame.Payload);
      finally FStateLock.Leave; end;
      FEvtAttach.SetEvent;
    end;
    AMQP_PERF_TRANSFER:    HandleTransfer(AFrame);
    AMQP_PERF_DISPOSITION: begin
      FStateLock.Enter;
      try FRecvDisp := DecodeDisposition(AFrame.Payload);
      finally FStateLock.Leave; end;
      FEvtDisp.SetEvent;
    end;
    AMQP_PERF_FLOW:  ;  // ignore — we handle credit statically
    AMQP_PERF_DETACH: begin
      FStateLock.Enter;
      try FRecvDetach := DecodeDetach(AFrame.Payload);
      finally FStateLock.Leave; end;
      FEvtDetach.SetEvent;
    end;
    AMQP_PERF_END:   FEvtEnd.SetEvent;
    AMQP_PERF_CLOSE: FEvtClose.SetEvent;
  end;
end;

procedure TAMQPClient.HandleTransfer(const AFrame: TAMQPFrame);
var
  LTransfer: TAMQPTransfer;
  LPerfEnd:  Integer;
  LMsg:      TBytes;
begin
  LTransfer := DecodeTransfer(AFrame.Payload);
  LPerfEnd  := GetPerfSize(AFrame.Payload);
  LMsg      := Copy(AFrame.Payload, LPerfEnd, Length(AFrame.Payload) - LPerfEnd);
  if Assigned(FOnMessage) then
    FOnMessage(LTransfer.Handle, LMsg);
end;

procedure TAMQPClient.Connect(const AHost: string; APort: Integer;
  const ASaslMech, AUser, APass: string);
var
  LHdr:      TIdBytes;
  LRest:     TIdBytes;
  LInitResp: TBytes;
  LSize:     Cardinal;
begin
  FTcp.Host := AHost;
  FTcp.Port := APort;
  FTcp.Connect;

  if ASaslMech <> '' then begin
    // Send SASL protocol header
    SendRaw(AMQPProtoHeader(True));
    // Read server SASL header (8 bytes)
    FTcp.IOHandler.ReadBytes(LHdr, 8, False);
    // Read SaslMechanisms frame synchronously
    FTcp.IOHandler.ReadBytes(LHdr, 4, False);
    LSize := (Cardinal(LHdr[0]) shl 24) or (Cardinal(LHdr[1]) shl 16) or
             (Cardinal(LHdr[2]) shl 8) or LHdr[3];
    FTcp.IOHandler.ReadBytes(LRest, Integer(LSize) - 4, False);
    // Build SASL initial response
    if SameText(ASaslMech, 'PLAIN') then begin
      var LUser := TEncoding.UTF8.GetBytes(AUser);
      var LPass := TEncoding.UTF8.GetBytes(APass);
      SetLength(LInitResp, 1 + Length(LUser) + 1 + Length(LPass));
      LInitResp[0] := 0;
      if Length(LUser) > 0 then Move(LUser[0], LInitResp[1], Length(LUser));
      LInitResp[1 + Length(LUser)] := 0;
      if Length(LPass) > 0 then Move(LPass[0], LInitResp[2 + Length(LUser)], Length(LPass));
    end else
      LInitResp := nil; // ANONYMOUS: empty response
    // Send SaslInit
    SendRaw(EncodeSASLFrame(EncodeSaslInit(ASaslMech, LInitResp)));
    // Read SaslOutcome
    FTcp.IOHandler.ReadBytes(LHdr, 4, False);
    LSize := (Cardinal(LHdr[0]) shl 24) or (Cardinal(LHdr[1]) shl 16) or
             (Cardinal(LHdr[2]) shl 8) or LHdr[3];
    FTcp.IOHandler.ReadBytes(LRest, Integer(LSize) - 4, False);
    // (outcome code assumed success)
  end;

  // Send AMQP protocol header
  SendRaw(AMQPProtoHeader(False));
  // Read server AMQP header
  FTcp.IOHandler.ReadBytes(LHdr, 8, False);

  // Start reader thread
  FReaderThread := TReaderThread.Create(Self);
end;

procedure TAMQPClient.Open(const AContainerID, AHostname: string;
  AMaxFrame, AIdleTimeout: Cardinal);
var A: TAMQPOpen;
begin
  A.ContainerID   := AContainerID;
  A.Hostname      := AHostname;
  A.MaxFrameSize  := AMaxFrame;
  A.ChannelMax    := 0;
  A.IdleTimeoutMs := AIdleTimeout;
  FEvtOpen.ResetEvent;
  SendRaw(EncodeAMQPFrame(0, EncodeOpen(A)));
  if not WaitFor(FEvtOpen) then
    raise Exception.Create('AMQP Open timeout');
end;

procedure TAMQPClient.Begin_;
var A: TAMQPBegin;
begin
  A.RemoteChannel  := 0;
  A.NextOutgoingID := 0;
  A.IncomingWindow := $7FFFFFFF;
  A.OutgoingWindow := $7FFFFFFF;
  A.HandleMax      := 4294967295;
  FEvtBegin.ResetEvent;
  SendRaw(EncodeAMQPFrame(FChannel, EncodeBegin(A)));
  if not WaitFor(FEvtBegin) then
    raise Exception.Create('AMQP Begin timeout');
end;

function TAMQPClient.AttachSender(const ATarget: string; AHandle: Cardinal): Boolean;
var A: TAMQPAttach;
begin
  A.Name              := 'sender-' + IntToStr(AHandle);
  A.Handle            := AHandle;
  A.Role              := AMQP_ROLE_SENDER;
  A.SndSettle         := AMQP_SND_UNSETTLED;
  A.RcvSettle         := AMQP_RCV_FIRST;
  A.Source            := '';
  A.Target            := ATarget;
  A.InitDeliveryCount := 0;
  FEvtAttach.ResetEvent;
  SendRaw(EncodeAMQPFrame(FChannel, EncodeAttach(A)));
  Result := WaitFor(FEvtAttach);
end;

function TAMQPClient.AttachReceiver(const ASource: string; AHandle: Cardinal;
  ACredit: Cardinal): Boolean;
var A: TAMQPAttach; F: TAMQPFlow;
begin
  A.Name              := 'receiver-' + IntToStr(AHandle);
  A.Handle            := AHandle;
  A.Role              := AMQP_ROLE_RECEIVER;
  A.SndSettle         := AMQP_SND_UNSETTLED;
  A.RcvSettle         := AMQP_RCV_FIRST;
  A.Source            := ASource;
  A.Target            := '';
  A.InitDeliveryCount := 0;
  FEvtAttach.ResetEvent;
  SendRaw(EncodeAMQPFrame(FChannel, EncodeAttach(A)));
  Result := WaitFor(FEvtAttach);
  if not Result then Exit;
  F.NextIncomingID := 0;
  F.IncomingWindow := $7FFFFFFF;
  F.NextOutgoingID := FNextDeliveryID;
  F.OutgoingWindow := 0;
  F.Handle         := AHandle;
  F.DeliveryCount  := 0;
  F.LinkCredit     := ACredit;
  SendRaw(EncodeAMQPFrame(FChannel, EncodeFlow(F)));
end;

function TAMQPClient.Send(AHandle: Cardinal; const APayload: TBytes;
  ASettled: Boolean): Boolean;
var
  T:            TAMQPTransfer;
  LPerfBytes:   TBytes;
  LDataSection: TBytes;
  LFramePayload: TBytes;
  LTag:         TBytes;
begin
  T.Handle     := AHandle;
  T.DeliveryID := FNextDeliveryID;
  SetLength(LTag, 4);
  LTag[0] := (FNextDeliveryID shr 24) and $FF;
  LTag[1] := (FNextDeliveryID shr 16) and $FF;
  LTag[2] := (FNextDeliveryID shr 8)  and $FF;
  LTag[3] :=  FNextDeliveryID and $FF;
  T.DeliveryTag := LTag;
  T.Settled     := ASettled;
  T.More        := False;
  Inc(FNextDeliveryID);

  LPerfBytes    := EncodeTransfer(T);
  LDataSection  := EncodeDataSection(APayload);
  SetLength(LFramePayload, Length(LPerfBytes) + Length(LDataSection));
  Move(LPerfBytes[0],   LFramePayload[0],                Length(LPerfBytes));
  Move(LDataSection[0], LFramePayload[Length(LPerfBytes)], Length(LDataSection));

  if not ASettled then FEvtDisp.ResetEvent;
  SendRaw(EncodeAMQPFrame(FChannel, LFramePayload));
  if ASettled then Exit(True);
  Result := WaitFor(FEvtDisp);
end;

procedure TAMQPClient.Detach(AHandle: Cardinal; AClosed: Boolean);
var A: TAMQPDetach;
begin
  A.Handle := AHandle;
  A.Closed := AClosed;
  FEvtDetach.ResetEvent;
  SendRaw(EncodeAMQPFrame(FChannel, EncodeDetach(A)));
  WaitFor(FEvtDetach);
end;

procedure TAMQPClient.End_;
begin
  FEvtEnd.ResetEvent;
  SendRaw(EncodeAMQPFrame(FChannel, EncodeEnd));
  WaitFor(FEvtEnd);
end;

procedure TAMQPClient.Close;
begin
  FEvtClose.ResetEvent;
  SendRaw(EncodeAMQPFrame(0, EncodeClose));
  WaitFor(FEvtClose);
end;

procedure TAMQPClient.Disconnect;
begin
  if FReaderThread <> nil then begin
    FReaderThread.Terminate;
    // Close the socket at the OS level to unblock blocking ReadBytes in reader thread
    try
      if FTcp.IOHandler <> nil then
        FTcp.IOHandler.CloseGracefully;
    except end;
    try FTcp.Disconnect; except end;
    FReaderThread.WaitFor;
    FreeAndNil(FReaderThread);
  end else begin
    try FTcp.Disconnect; except end;
  end;
  FNextDeliveryID := 0;
end;

end.
