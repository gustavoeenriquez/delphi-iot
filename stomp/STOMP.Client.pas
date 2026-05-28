unit STOMP.Client;

{
  STOMP 1.1/1.2 client over TCP (RabbitMQ / ActiveMQ compatible).

  Wire helpers (also callable by a mock broker or any code with a TIdIOHandler):
    ReadSTOMPFrame(AIO)          — blocking; caller owns the returned TSTOMPFrame
    WriteSTOMPFrame(AIO, AFrame) — encodes AFrame and writes all bytes

  TSTOMPClient:
    Connect(Host, Port, VHost, Login, Passcode, TimeoutMs)
      Sends STOMP frame, starts reader thread, waits up to TimeoutMs for CONNECTED.
      Raises ESTOMPConnectError on timeout or connection failure.

    Disconnect
      Sends DISCONNECT, stops reader thread, closes socket.

    Subscribe(Destination, OnMessage, AckMode) → SubId ("sub-0", "sub-1", …)
    Unsubscribe(SubId)

    Send(Destination, Body, ContentType)
    SendText(Destination, Body)

    Ack(MessageId, SubId) / Nack(MessageId, SubId)

  Callbacks fire on the reader thread — keep them short and non-blocking.
  Shared state accessed from a callback must be synchronised by the caller.
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Generics.Collections,
  IdTCPClient,
  IdIOHandler,
  STOMP.Types;

type
  TSTOMPClient = class;

  TSTOMPReaderThread = class(TThread)
  private
    FClient: TSTOMPClient;
  protected
    procedure Execute; override;
  public
    constructor Create(AClient: TSTOMPClient);
  end;

  TSTOMPClient = class
  private
    FSocket:       TIdTCPClient;
    FReader:       TSTOMPReaderThread;
    FLock:         TCriticalSection;
    FConnectEvent: TEvent;
    FSubs:         TDictionary<string, TSTOMPMessageEvent>;
    FSubCounter:   Integer;
    FConnected:    Boolean;

    FOnMessage:    TSTOMPMessageEvent;
    FOnError:      TSTOMPErrorEvent;
    FOnConnect:    TProc;
    FOnDisconnect: TProc;

    procedure HandleFrame(AFrame: TSTOMPFrame);
    procedure SendFrame(AFrame: TSTOMPFrame);
  public
    constructor Create;
    destructor  Destroy; override;

    procedure Connect(const AHost: string; APort: Integer;
                      const AVirtualHost: string = '/';
                      const ALogin:       string = '';
                      const APasscode:    string = '';
                      AConnectTimeoutMs:  Integer = 5000);
    procedure Disconnect;

    function  Subscribe(const ADestination: string;
                        AOnMessage: TSTOMPMessageEvent;
                        AAckMode: TSTOMPAckMode = amAuto): string;
    procedure Unsubscribe(const ASubId: string);

    procedure Send(const ADestination: string; const ABody: TBytes;
                   const AContentType: string = 'application/octet-stream');
    procedure SendText(const ADestination, ABody: string;
                       const AContentType: string = 'text/plain;charset=UTF-8');

    procedure Ack(const AMessageId, ASubId: string);
    procedure Nack(const AMessageId, ASubId: string);

    property IsConnected:  Boolean            read FConnected;
    property OnMessage:    TSTOMPMessageEvent read FOnMessage    write FOnMessage;
    property OnError:      TSTOMPErrorEvent   read FOnError      write FOnError;
    property OnConnect:    TProc              read FOnConnect    write FOnConnect;
    property OnDisconnect: TProc              read FOnDisconnect write FOnDisconnect;
  end;

// Low-level helpers — usable by a mock broker or any code with a TIdIOHandler.
function  ReadSTOMPFrame(AIO: TIdIOHandler): TSTOMPFrame;
procedure WriteSTOMPFrame(AIO: TIdIOHandler; AFrame: TSTOMPFrame);

implementation

uses
  IdGlobal;

{ Wire helpers }

function ReadSTOMPFrame(AIO: TIdIOHandler): TSTOMPFrame;
var
  LLine:       string;
  LKey, LVal:  string;
  LColPos:     Integer;
  LContentLen: Integer;
  LIdBytes:    TIdBytes;
  LBodyBuf:    TBytesStream;
  B:           Byte;
begin
  // Skip leading heartbeat newlines (STOMP 1.1 §8)
  repeat
    LLine := AIO.ReadLn(#10);
    LLine := LLine.TrimRight([#13]);
  until LLine <> '';

  Result      := TSTOMPFrame.Create(LLine.Trim);
  LContentLen := -1;

  // Read header lines until blank line
  while True do
  begin
    LLine := AIO.ReadLn(#10);
    LLine := LLine.TrimRight([#13]);
    if LLine = '' then Break;
    LColPos := Pos(':', LLine);
    if LColPos > 0 then
    begin
      LKey := Copy(LLine, 1, LColPos - 1);
      LVal := Copy(LLine, LColPos + 1, MaxInt);
      Result.SetHeader(LKey, LVal);
      if LKey = 'content-length' then
        LContentLen := StrToIntDef(LVal, -1);
    end;
  end;

  // Read body
  if LContentLen >= 0 then
  begin
    AIO.ReadBytes(LIdBytes, LContentLen, False);
    SetLength(Result.Body, LContentLen);
    if LContentLen > 0 then
      Move(LIdBytes[0], Result.Body[0], LContentLen);
    AIO.ReadByte;  // consume NULL terminator
  end
  else
  begin
    // Read byte-by-byte until the NULL frame terminator
    LBodyBuf := TBytesStream.Create;
    try
      repeat
        B := AIO.ReadByte;
        if B <> 0 then LBodyBuf.Write(B, 1);
      until B = 0;
      Result.Body := Copy(LBodyBuf.Bytes, 0, LBodyBuf.Size);
    finally
      LBodyBuf.Free;
    end;
  end;
end;

procedure WriteSTOMPFrame(AIO: TIdIOHandler; AFrame: TSTOMPFrame);
var
  LSrc: TBytes;
  LDst: TIdBytes;
  LLen: Integer;
begin
  LSrc := AFrame.Encode;
  LLen := Length(LSrc);
  SetLength(LDst, LLen);
  if LLen > 0 then Move(LSrc[0], LDst[0], LLen);
  AIO.Write(LDst);
end;

{ TSTOMPReaderThread }

constructor TSTOMPReaderThread.Create(AClient: TSTOMPClient);
begin
  inherited Create(True);
  FClient         := AClient;
  FreeOnTerminate := False;
end;

procedure TSTOMPReaderThread.Execute;
var
  LFrame: TSTOMPFrame;
begin
  while not Terminated do
  try
    LFrame := ReadSTOMPFrame(FClient.FSocket.IOHandler);
    if Assigned(LFrame) then
    try
      FClient.HandleFrame(LFrame);
    finally
      LFrame.Free;
    end;
  except
    on E: Exception do
    begin
      if not Terminated then
      begin
        FClient.FLock.Acquire;
        try
          FClient.FConnected := False;
        finally
          FClient.FLock.Release;
        end;
        if Assigned(FClient.FOnError) then
          FClient.FOnError('Reader error', E.Message);
        if Assigned(FClient.FOnDisconnect) then
          FClient.FOnDisconnect();
      end;
      Break;
    end;
  end;
end;

{ TSTOMPClient }

constructor TSTOMPClient.Create;
begin
  inherited Create;
  FSocket       := TIdTCPClient.Create(nil);
  FLock         := TCriticalSection.Create;
  FConnectEvent := TEvent.Create(nil, True, False, '');
  FSubs         := TDictionary<string, TSTOMPMessageEvent>.Create;
  FSubCounter   := 0;
  FConnected    := False;
end;

destructor TSTOMPClient.Destroy;
begin
  if FConnected then
  try
    Disconnect;
  except
  end;
  if Assigned(FReader) then
  begin
    FReader.Terminate;
    FSocket.Disconnect;
    FReader.WaitFor;
    FreeAndNil(FReader);
  end;
  FSubs.Free;
  FConnectEvent.Free;
  FLock.Free;
  FSocket.Free;
  inherited;
end;

procedure TSTOMPClient.SendFrame(AFrame: TSTOMPFrame);
begin
  FLock.Acquire;
  try
    WriteSTOMPFrame(FSocket.IOHandler, AFrame);
  finally
    FLock.Release;
  end;
end;

procedure TSTOMPClient.HandleFrame(AFrame: TSTOMPFrame);
var
  LDest, LMsgId, LSubId: string;
  LSub, LAll:            TSTOMPMessageEvent;
begin
  if AFrame.Command = 'CONNECTED' then
  begin
    FLock.Acquire;
    try
      FConnected := True;
    finally
      FLock.Release;
    end;
    FConnectEvent.SetEvent;
    if Assigned(FOnConnect) then FOnConnect();
  end
  else if AFrame.Command = 'MESSAGE' then
  begin
    LDest  := AFrame.GetHeader('destination');
    LMsgId := AFrame.GetHeader('message-id');
    LSubId := AFrame.GetHeader('subscription');
    // Copy callback references while holding the lock, then call outside it
    // so that Ack/Nack (which also acquire FLock) can be called from callbacks.
    FLock.Acquire;
    try
      FSubs.TryGetValue(LSubId, LSub);
      LAll := FOnMessage;
    finally
      FLock.Release;
    end;
    if Assigned(LSub) then LSub(LDest, LMsgId, AFrame.Body, AFrame);
    if Assigned(LAll) then LAll(LDest, LMsgId, AFrame.Body, AFrame);
  end
  else if AFrame.Command = 'ERROR' then
  begin
    if Assigned(FOnError) then
      FOnError(AFrame.GetHeader('message'),
               TEncoding.UTF8.GetString(AFrame.Body));
  end;
  // RECEIPT frames are silently discarded
end;

procedure TSTOMPClient.Connect(const AHost: string; APort: Integer;
                                const AVirtualHost, ALogin, APasscode: string;
                                AConnectTimeoutMs: Integer);
var
  LFrame: TSTOMPFrame;
begin
  FSocket.Host := AHost;
  FSocket.Port := APort;
  FSocket.Connect;

  LFrame := TSTOMPFrame.Create('STOMP');
  try
    LFrame.SetHeader('accept-version', '1.2,1.1');
    LFrame.SetHeader('host',           AVirtualHost);
    if ALogin    <> '' then LFrame.SetHeader('login',    ALogin);
    if APasscode <> '' then LFrame.SetHeader('passcode', APasscode);
    WriteSTOMPFrame(FSocket.IOHandler, LFrame);
  finally
    LFrame.Free;
  end;

  FConnectEvent.ResetEvent;
  FReader := TSTOMPReaderThread.Create(Self);
  FReader.Start;

  if FConnectEvent.WaitFor(AConnectTimeoutMs) <> wrSignaled then
  begin
    FReader.Terminate;
    FSocket.Disconnect;
    FReader.WaitFor;
    FreeAndNil(FReader);
    raise ESTOMPConnectError.Create('STOMP CONNECTED not received within timeout');
  end;
end;

procedure TSTOMPClient.Disconnect;
var
  LFrame: TSTOMPFrame;
begin
  if not FConnected then Exit;

  LFrame := TSTOMPFrame.Create('DISCONNECT');
  try
    LFrame.SetHeader('receipt', 'bye');
    try SendFrame(LFrame); except end;
  finally
    LFrame.Free;
  end;

  // Terminate first so that the reader thread's exception handler knows this
  // is a clean shutdown (Terminated = True) and does not fire error events.
  if Assigned(FReader) then FReader.Terminate;
  FSocket.Disconnect;  // unblocks the reader thread's ReadLn/ReadByte
  if Assigned(FReader) then
  begin
    FReader.WaitFor;
    FreeAndNil(FReader);
  end;

  FLock.Acquire;
  try
    FConnected  := False;
    FSubCounter := 0;
    FSubs.Clear;
  finally
    FLock.Release;
  end;

  if Assigned(FOnDisconnect) then FOnDisconnect();
end;

function TSTOMPClient.Subscribe(const ADestination: string;
                                 AOnMessage: TSTOMPMessageEvent;
                                 AAckMode: TSTOMPAckMode): string;
var
  LFrame: TSTOMPFrame;
  LSubId: string;
begin
  FLock.Acquire;
  try
    LSubId := 'sub-' + IntToStr(FSubCounter);
    Inc(FSubCounter);
    FSubs.AddOrSetValue(LSubId, AOnMessage);
  finally
    FLock.Release;
  end;

  LFrame := TSTOMPFrame.Create('SUBSCRIBE');
  try
    LFrame.SetHeader('id',          LSubId);
    LFrame.SetHeader('destination', ADestination);
    LFrame.SetHeader('ack',         AckModeStr[AAckMode]);
    SendFrame(LFrame);
  finally
    LFrame.Free;
  end;

  Result := LSubId;
end;

procedure TSTOMPClient.Unsubscribe(const ASubId: string);
var
  LFrame: TSTOMPFrame;
begin
  FLock.Acquire;
  try
    FSubs.Remove(ASubId);
  finally
    FLock.Release;
  end;

  LFrame := TSTOMPFrame.Create('UNSUBSCRIBE');
  try
    LFrame.SetHeader('id', ASubId);
    SendFrame(LFrame);
  finally
    LFrame.Free;
  end;
end;

procedure TSTOMPClient.Send(const ADestination: string; const ABody: TBytes;
                             const AContentType: string);
var
  LFrame: TSTOMPFrame;
begin
  LFrame := TSTOMPFrame.Create('SEND');
  try
    LFrame.SetHeader('destination',  ADestination);
    LFrame.SetHeader('content-type', AContentType);
    LFrame.Body := Copy(ABody);
    SendFrame(LFrame);
  finally
    LFrame.Free;
  end;
end;

procedure TSTOMPClient.SendText(const ADestination, ABody: string;
                                 const AContentType: string);
begin
  Send(ADestination, TEncoding.UTF8.GetBytes(ABody), AContentType);
end;

procedure TSTOMPClient.Ack(const AMessageId, ASubId: string);
var
  LFrame: TSTOMPFrame;
begin
  LFrame := TSTOMPFrame.Create('ACK');
  try
    LFrame.SetHeader('id',           AMessageId);
    LFrame.SetHeader('subscription', ASubId);
    SendFrame(LFrame);
  finally
    LFrame.Free;
  end;
end;

procedure TSTOMPClient.Nack(const AMessageId, ASubId: string);
var
  LFrame: TSTOMPFrame;
begin
  LFrame := TSTOMPFrame.Create('NACK');
  try
    LFrame.SetHeader('id',           AMessageId);
    LFrame.SetHeader('subscription', ASubId);
    SendFrame(LFrame);
  finally
    LFrame.Free;
  end;
end;

end.
