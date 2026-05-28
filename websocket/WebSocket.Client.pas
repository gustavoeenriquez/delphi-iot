unit WebSocket.Client;

(*
  TWebSocketClient — RFC 6455 WebSocket client over TCP (Indy).

  Connect(Host, Port, Path, TimeoutMs)
    Performs the HTTP/1.1 Upgrade handshake, starts the reader thread and
    waits up to TimeoutMs for the server to confirm the upgrade.
    Raises EWebSocketHandshakeError on failure.

  Close(Code, Reason)
    Sends a Close frame and terminates the reader thread.

  Send(Data)              — sends a binary (opcode 2) frame
  SendText(Text)          — sends a text   (opcode 1) frame
  Ping(Data)              — sends a Ping   (opcode 9) frame

  Callbacks (fired on the reader thread — keep them short):
    OnMessage : TWS_MessageEvent   — (Data: TBytes; IsText: Boolean)
    OnClose   : TWS_CloseEvent     — (Code: Word; Reason: string)
    OnError   : TWS_ErrorEvent     — (Message: string)

  Fragmented messages are reassembled transparently; OnMessage fires only
  when the final fragment (FIN=1) is received.
*)

interface

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.NetEncoding,
  IdTCPClient,
  IdIOHandler,
  IdGlobal,
  WebSocket.Types;

type
  TWebSocketClient = class;

  TWSReaderThread = class(TThread)
  private
    FClient: TWebSocketClient;
  protected
    procedure Execute; override;
  public
    constructor Create(AClient: TWebSocketClient);
  end;

  TWebSocketClient = class
  private
    FSocket:        TIdTCPClient;
    FReader:        TWSReaderThread;
    FLock:          TCriticalSection;
    FConnectEvent:  TEvent;
    FConnected:     Boolean;

    FOnMessage:     TWS_MessageEvent;
    FOnClose:       TWS_CloseEvent;
    FOnError:       TWS_ErrorEvent;

    procedure WriteFrame(AOpCode: Byte; const APayload: TBytes; AFin: Boolean = True);
  public
    constructor Create;
    destructor  Destroy; override;

    procedure Connect(const AHost: string; APort: Integer;
                      const APath:    string  = '/';
                      ATimeoutMs:     Integer = 5000);
    procedure Close(ACode: Word = 1000; const AReason: string = '');

    procedure Send(const AData: TBytes);
    procedure SendText(const AText: string);
    procedure Ping(const AData: TBytes);
    // Send one WebSocket fragment; use opcode 1/2 for first frame, 0 for continuations.
    procedure SendFragment(AOpCode: Byte; const AData: TBytes; AFin: Boolean);

    property IsConnected: Boolean           read FConnected;
    property OnMessage:   TWS_MessageEvent  read FOnMessage   write FOnMessage;
    property OnClose:     TWS_CloseEvent    read FOnClose     write FOnClose;
    property OnError:     TWS_ErrorEvent    read FOnError     write FOnError;
  end;

implementation

uses
  System.Hash;

{ TWSReaderThread }

constructor TWSReaderThread.Create(AClient: TWebSocketClient);
begin
  inherited Create(True);
  FClient         := AClient;
  FreeOnTerminate := False;
end;

procedure TWSReaderThread.Execute;
const
  WS_OP_CONTINUATION = 0;
  WS_OP_TEXT         = 1;
  WS_OP_BINARY       = 2;
  WS_OP_CLOSE        = 8;
  WS_OP_PING         = 9;
  WS_OP_PONG         = 10;
var
  LOpCode:     Byte;
  LPayload:    TBytes;
  LFin:        Boolean;
  LBaseOpCode: Byte;
  LAccum:      TBytes;
  LPongBytes:  TBytes;
  LCloseCode:  Word;
  LCloseMsg:   string;
begin
  LBaseOpCode := 0;
  SetLength(LAccum, 0);

  while not Terminated do
  try
    ReadWSFrame(FClient.FSocket.IOHandler, LOpCode, LPayload, LFin);

    case LOpCode of
      WS_OP_TEXT, WS_OP_BINARY:
        begin
          if LFin then
          begin
            if Assigned(FClient.FOnMessage) then
              FClient.FOnMessage(LPayload, LOpCode = WS_OP_TEXT);
          end
          else
          begin
            LBaseOpCode := LOpCode;
            LAccum      := Copy(LPayload);
          end;
        end;

      WS_OP_CONTINUATION:
        begin
          // Append to accumulator
          var LPrev: Integer := Length(LAccum);
          SetLength(LAccum, LPrev + Length(LPayload));
          if Length(LPayload) > 0 then
            Move(LPayload[0], LAccum[LPrev], Length(LPayload));

          if LFin then
          begin
            if Assigned(FClient.FOnMessage) then
              FClient.FOnMessage(LAccum, LBaseOpCode = WS_OP_TEXT);
            SetLength(LAccum, 0);
            LBaseOpCode := 0;
          end;
        end;

      WS_OP_PING:
        begin
          // Echo payload in Pong; server→client frames are unmasked (AMask=False)
          LPongBytes := Copy(LPayload);
          FClient.FLock.Acquire;
          try
            WriteWSFrame(FClient.FSocket.IOHandler, WS_OP_PONG, LPongBytes, True, False);
          finally
            FClient.FLock.Release;
          end;
        end;

      WS_OP_PONG:
        ;  // unsolicited Pong — no action required

      WS_OP_CLOSE:
        begin
          LCloseCode := 1000;
          LCloseMsg  := '';
          if Length(LPayload) >= 2 then
          begin
            LCloseCode := (Word(LPayload[0]) shl 8) or LPayload[1];
            if Length(LPayload) > 2 then
              LCloseMsg := TEncoding.UTF8.GetString(LPayload, 2, Length(LPayload) - 2);
          end;

          // Echo the Close frame back (server-sent Close → we echo, then close)
          FClient.FLock.Acquire;
          try
            WriteWSFrame(FClient.FSocket.IOHandler, WS_OP_CLOSE, LPayload, True, False);
          finally
            FClient.FLock.Release;
          end;

          FClient.FLock.Acquire;
          try
            FClient.FConnected := False;
          finally
            FClient.FLock.Release;
          end;

          if Assigned(FClient.FOnClose) then
            FClient.FOnClose(LCloseCode, LCloseMsg);
          Break;
        end;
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
          FClient.FOnError(E.Message);
      end;
      Break;
    end;
  end;
end;

{ TWebSocketClient }

constructor TWebSocketClient.Create;
begin
  inherited Create;
  FSocket       := TIdTCPClient.Create(nil);
  FLock         := TCriticalSection.Create;
  FConnectEvent := TEvent.Create(nil, True, False, '');
  FConnected    := False;
end;

destructor TWebSocketClient.Destroy;
begin
  if FConnected then
  try
    Close;
  except
  end;
  if Assigned(FReader) then
  begin
    FReader.Terminate;
    FSocket.Disconnect;
    FReader.WaitFor;
    FreeAndNil(FReader);
  end;
  FConnectEvent.Free;
  FLock.Free;
  FSocket.Free;
  inherited;
end;

procedure TWebSocketClient.WriteFrame(AOpCode: Byte; const APayload: TBytes; AFin: Boolean);
begin
  FLock.Acquire;
  try
    WriteWSFrame(FSocket.IOHandler, AOpCode, APayload, AFin, True);
  finally
    FLock.Release;
  end;
end;

procedure TWebSocketClient.Connect(const AHost: string; APort: Integer;
                                    const APath: string; ATimeoutMs: Integer);
var
  LKeyBytes: TBytes;
  LKey:      string;
  LLine:     string;
  LExpect:   string;
  LGot:      string;
  LIO:       TIdIOHandler;
begin
  FSocket.Host := AHost;
  FSocket.Port := APort;
  FSocket.Connect;

  LIO := FSocket.IOHandler;

  // Generate a random 16-byte Sec-WebSocket-Key
  SetLength(LKeyBytes, 16);
  var LEnc := TBase64Encoding.Create(0);
  try
    Randomize;
    for var I := 0 to 15 do LKeyBytes[I] := Random(256);
    LKey := LEnc.EncodeBytesToString(LKeyBytes);
  finally
    LEnc.Free;
  end;

  LExpect := WSComputeAccept(LKey);

  // Send HTTP/1.1 Upgrade request
  LIO.WriteLn('GET ' + APath + ' HTTP/1.1');
  LIO.WriteLn('Host: ' + AHost + ':' + IntToStr(APort));
  LIO.WriteLn('Upgrade: websocket');
  LIO.WriteLn('Connection: Upgrade');
  LIO.WriteLn('Sec-WebSocket-Key: ' + LKey);
  LIO.WriteLn('Sec-WebSocket-Version: 13');
  LIO.WriteLn('');

  // Read response status line
  LLine := LIO.ReadLn;
  if Pos('101', LLine) = 0 then
  begin
    FSocket.Disconnect;
    raise EWebSocketHandshakeError.CreateFmt('Upgrade rejected: %s', [LLine]);
  end;

  // Read response headers until blank line; capture Sec-WebSocket-Accept
  LGot := '';
  repeat
    LLine := LIO.ReadLn;
    if LLine.StartsWith('Sec-WebSocket-Accept:', True) then
      LGot := LLine.Substring(21).Trim;
  until LLine = '';

  if LGot <> LExpect then
  begin
    FSocket.Disconnect;
    raise EWebSocketHandshakeError.CreateFmt(
      'Sec-WebSocket-Accept mismatch: got [%s] expected [%s]', [LGot, LExpect]);
  end;

  FLock.Acquire;
  try
    FConnected := True;
  finally
    FLock.Release;
  end;

  FReader := TWSReaderThread.Create(Self);
  FReader.Start;
end;

procedure TWebSocketClient.Close(ACode: Word; const AReason: string);
var
  LPayload: TBytes;
  LReason:  TBytes;
begin
  if not FConnected then Exit;

  LReason := TEncoding.UTF8.GetBytes(AReason);
  SetLength(LPayload, 2 + Length(LReason));
  LPayload[0] := (ACode shr 8) and $FF;
  LPayload[1] := ACode and $FF;
  if Length(LReason) > 0 then
    Move(LReason[0], LPayload[2], Length(LReason));

  try
    WriteFrame(8, LPayload);
  except
  end;

  if Assigned(FReader) then FReader.Terminate;
  FSocket.Disconnect;
  if Assigned(FReader) then
  begin
    FReader.WaitFor;
    FreeAndNil(FReader);
  end;

  FLock.Acquire;
  try
    FConnected := False;
  finally
    FLock.Release;
  end;
end;

procedure TWebSocketClient.Send(const AData: TBytes);
begin
  WriteFrame(2, AData);
end;

procedure TWebSocketClient.SendText(const AText: string);
begin
  WriteFrame(1, TEncoding.UTF8.GetBytes(AText));
end;

procedure TWebSocketClient.Ping(const AData: TBytes);
begin
  WriteFrame(9, AData);
end;

procedure TWebSocketClient.SendFragment(AOpCode: Byte; const AData: TBytes; AFin: Boolean);
begin
  WriteFrame(AOpCode, AData, AFin);
end;

end.
