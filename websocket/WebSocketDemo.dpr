program WebSocketDemo;

{$APPTYPE CONSOLE}
{$R *.res}

(*
  WebSocket (RFC 6455) codec + in-process loopback test suite.

  Tests:
    1. Codec        — WSComputeAccept RFC vector; ReadWSFrame / WriteWSFrame
                      roundtrip for text, binary, ping, fragmented frames,
                      all three payload-length ranges.
    2. Echo server  — TWebSocketClient connects to an in-process
                      TIdTCPServer echo server; send / receive text and
                      binary frames, ping/pong, fragmented messages,
                      clean close.

  The echo server:
    - Completes the HTTP/1.1 Upgrade handshake.
    - Reads frames with ReadWSFrame (unmasked; server-side).
    - Echoes text and binary frames back verbatim (unmasked).
    - Responds to Ping with Pong.
    - Echoes the Close frame and closes the connection.
*)

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.NetEncoding,
  System.Hash,
  IdTCPServer,
  IdCustomTCPServer,
  IdTCPConnection,
  IdContext,
  IdYarn,
  IdIOHandler,
  IdIOHandlerStream,
  IdGlobal,
  WebSocket.Types  in 'WebSocket.Types.pas',
  WebSocket.Client in 'WebSocket.Client.pas';

const
  SERVER_PORT = 62764;

var
  GPass, GFail: Integer;
  GServer:      TIdTCPServer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Echo server ───────────────────────────────────────────────────────────────
//
// On each new connection TIdTCPServer calls Execute in a loop.
// The first call reads the HTTP Upgrade request and sends 101.
// Subsequent calls read one WebSocket frame and echo it back.

type
  TEchoContext = class(TIdServerContext)
  public
    Upgraded: Boolean;
    constructor Create(AConnection: TIdTCPConnection; AYarn: TIdYarn;
                       AList: TIdContextThreadList = nil); override;
  end;

constructor TEchoContext.Create(AConnection: TIdTCPConnection; AYarn: TIdYarn;
                                 AList: TIdContextThreadList = nil);
begin
  inherited Create(AConnection, AYarn, AList);
  Upgraded := False;
end;

type
  TEchoHandler = class
  public
    procedure Execute(AContext: TIdContext);
  end;

procedure TEchoHandler.Execute(AContext: TIdContext);
var
  LCtx:     TEchoContext;
  LIO:      TIdIOHandler;
  LLine:    string;
  LKey:     string;
  LColPos:  Integer;
  LOpCode:  Byte;
  LPayload: TBytes;
  LFin:     Boolean;
  LCloseEcho: TBytes;
begin
  LCtx := TEchoContext(AContext);
  LIO  := AContext.Connection.IOHandler;

  if not LCtx.Upgraded then
  begin
    // Read HTTP request line
    LLine := LIO.ReadLn;
    if Pos('GET', LLine) = 0 then Exit;

    // Read headers; capture Sec-WebSocket-Key
    LKey := '';
    repeat
      LLine := LIO.ReadLn;
      LColPos := Pos(':', LLine);
      if LColPos > 0 then
      begin
        var LHdrName := LLine.Substring(0, LColPos - 1).Trim;
        var LHdrVal  := LLine.Substring(LColPos).Trim;
        if SameText(LHdrName, 'Sec-WebSocket-Key') then
          LKey := LHdrVal;
      end;
    until (LLine = '') or (LLine = #13);

    var LAccept := WSComputeAccept(LKey);

    LIO.WriteLn('HTTP/1.1 101 Switching Protocols');
    LIO.WriteLn('Upgrade: websocket');
    LIO.WriteLn('Connection: Upgrade');
    LIO.WriteLn('Sec-WebSocket-Accept: ' + LAccept);
    LIO.WriteLn('');

    LCtx.Upgraded := True;
    Exit;
  end;

  // Read one client frame (client frames are always masked)
  ReadWSFrame(LIO, LOpCode, LPayload, LFin);

  case LOpCode of
    1, 2:  // Text or Binary — echo back unmasked
      WriteWSFrame(LIO, LOpCode, LPayload, LFin, False);

    0:  // Continuation — echo continuation frame unmasked
      WriteWSFrame(LIO, 0, LPayload, LFin, False);

    9:  // Ping — respond with Pong
      WriteWSFrame(LIO, 10, LPayload, True, False);

    8:  // Close — echo Close then let the connection end naturally
      begin
        // Build echo payload (same status + reason if present)
        if Length(LPayload) >= 2 then
          LCloseEcho := Copy(LPayload)
        else
        begin
          SetLength(LCloseEcho, 2);
          LCloseEcho[0] := $03; LCloseEcho[1] := $E8;  // 1000
        end;
        WriteWSFrame(LIO, 8, LCloseEcho, True, False);
        AContext.Connection.Disconnect;
      end;
  end;
end;

// ── Test 1: Codec ─────────────────────────────────────────────────────────────

procedure TestCodec;
var
  LAccept: string;
  LPipe:   TMemoryStream;
  LFakeIO: TIdIOHandlerStream;
  LOpCode: Byte;
  LPayload, LOut: TBytes;
  LFin:    Boolean;
begin
  Writeln('--- Test 1: Codec ---');

  // RFC 6455 §1.3 test vector
  LAccept := WSComputeAccept('dGhlIHNhbXBsZSBub25jZQ==');
  Chk('WSComputeAccept RFC vector', LAccept = 's3pPLMBiTxaQ9kYGzzhZRbK+xOo=');

  // Roundtrip via TIdIOHandlerStream acting as a loopback pipe
  LPipe   := TMemoryStream.Create;
  LFakeIO := TIdIOHandlerStream.Create(nil, LPipe, LPipe);
  LFakeIO.FreeStreams := False;  // we own LPipe; IOHandler must not free it
  try
    LFakeIO.Open;

    // --- Short text frame, masked (client→server) ---
    LOut := TEncoding.UTF8.GetBytes('hi');
    WriteWSFrame(LFakeIO, 1, LOut, True, True);
    LPipe.Position := 0;
    ReadWSFrame(LFakeIO, LOpCode, LPayload, LFin);
    Chk('Short text: opcode = 1',   LOpCode = 1);
    Chk('Short text: FIN = True',   LFin);
    Chk('Short text: payload = hi', TEncoding.UTF8.GetString(LPayload) = 'hi');

    // --- Binary frame, unmasked (server→client) ---
    LPipe.Clear; LPipe.Position := 0;
    LOut := TBytes.Create($CA, $FE, $BA, $BE);
    WriteWSFrame(LFakeIO, 2, LOut, True, False);
    LPipe.Position := 0;
    ReadWSFrame(LFakeIO, LOpCode, LPayload, LFin);
    Chk('Binary unmasked: opcode = 2',       LOpCode = 2);
    Chk('Binary unmasked: payload preserved',
        (Length(LPayload) = 4) and
        (LPayload[0] = $CA) and (LPayload[3] = $BE));

    // --- 126-byte boundary (extended 16-bit length) ---
    LPipe.Clear; LPipe.Position := 0;
    SetLength(LOut, 126);
    for var I := 0 to 125 do LOut[I] := Byte(I);
    WriteWSFrame(LFakeIO, 2, LOut, True, True);
    LPipe.Position := 0;
    ReadWSFrame(LFakeIO, LOpCode, LPayload, LFin);
    Chk('126-byte: length = 126',            Length(LPayload) = 126);
    Chk('126-byte: last byte = 125',         LPayload[125] = 125);

    // --- 65536-byte boundary (extended 64-bit length) ---
    LPipe.Clear; LPipe.Position := 0;
    SetLength(LOut, 65536);
    for var I := 0 to 65535 do LOut[I] := Byte(I and $FF);
    WriteWSFrame(LFakeIO, 2, LOut, True, False);
    LPipe.Position := 0;
    ReadWSFrame(LFakeIO, LOpCode, LPayload, LFin);
    Chk('65536-byte: length = 65536',        Length(LPayload) = 65536);
    Chk('65536-byte: byte[1000] = 232',      LPayload[1000] = Byte(1000 and $FF));

    // --- Ping frame ---
    LPipe.Clear; LPipe.Position := 0;
    LOut := TEncoding.UTF8.GetBytes('ping-data');
    WriteWSFrame(LFakeIO, 9, LOut, True, True);
    LPipe.Position := 0;
    ReadWSFrame(LFakeIO, LOpCode, LPayload, LFin);
    Chk('Ping: opcode = 9',                  LOpCode = 9);
    Chk('Ping: payload = ping-data',
        TEncoding.UTF8.GetString(LPayload) = 'ping-data');

    // --- Fragmented: FIN=0 first frame ---
    LPipe.Clear; LPipe.Position := 0;
    LOut := TEncoding.UTF8.GetBytes('frag');
    WriteWSFrame(LFakeIO, 1, LOut, False, True);   // FIN=0
    LPipe.Position := 0;
    ReadWSFrame(LFakeIO, LOpCode, LPayload, LFin);
    Chk('Fragment: FIN = False',             not LFin);
    Chk('Fragment: opcode = 1',              LOpCode = 1);

  finally
    LFakeIO.Free;
    LPipe.Free;
  end;
end;

// ── Test 2: Client ↔ echo server ─────────────────────────────────────────────

procedure TestEchoServer;
var
  LClient:     TWebSocketClient;
  LEvt:        TEvent;
  LTextGot:    string;
  LBinGot:     TBytes;
  LIsText:     Boolean;
  LCloseCode:  Word;
  LCloseReason:string;
  LFragGot:    TBytes;
  LFragIsText: Boolean;
begin
  Writeln;
  Writeln('--- Test 2: Echo server ---');

  LEvt := TEvent.Create(nil, False, False, '');  // auto-reset
  try

    // ── Connect ──
    LClient := TWebSocketClient.Create;
    try
      LClient.Connect('127.0.0.1', SERVER_PORT, '/');
      Chk('Connect: IsConnected = True', LClient.IsConnected);

      // ── SendText roundtrip ──
      LTextGot := '';
      LClient.OnMessage :=
        procedure(const AData: TBytes; AIsText: Boolean)
        begin
          LTextGot := TEncoding.UTF8.GetString(AData);
          LIsText  := AIsText;
          LEvt.SetEvent;
        end;

      LClient.SendText('hello websocket');
      Chk('Text echo: received within 1s',
          LEvt.WaitFor(1000) = wrSignaled);
      Chk('Text echo: body = hello websocket', LTextGot = 'hello websocket');
      Chk('Text echo: IsText = True',          LIsText);

      // ── Binary roundtrip ──
      LClient.OnMessage :=
        procedure(const AData: TBytes; AIsText: Boolean)
        begin
          LBinGot := Copy(AData);
          LIsText := AIsText;
          LEvt.SetEvent;
        end;

      LClient.Send(TBytes.Create($DE, $AD, $BE, $EF));
      Chk('Binary echo: received within 1s',
          LEvt.WaitFor(1000) = wrSignaled);
      Chk('Binary echo: bytes preserved',
          (Length(LBinGot) = 4) and
          (LBinGot[0] = $DE) and (LBinGot[3] = $EF));
      Chk('Binary echo: IsText = False', not LIsText);

      // ── Ping / Pong ── (Pong is handled inside TWSReaderThread; no OnMessage)
      // We verify that sending a Ping does not raise and the connection stays up.
      LClient.Ping(TEncoding.UTF8.GetBytes('chk'));
      // Small delay so the Pong arrives and is consumed before next send
      Sleep(200);
      Chk('Ping: connection still alive after ping', LClient.IsConnected);

      // ── Fragmented message ──
      // Send two frames manually through the underlying IOHandler (bypassing
      // TWebSocketClient.Send so we can set FIN=0 on the first one).
      LClient.OnMessage :=
        procedure(const AData: TBytes; AIsText: Boolean)
        begin
          LFragGot    := Copy(AData);
          LFragIsText := AIsText;
          LEvt.SetEvent;
        end;

      // Use SendFragment to send a fragmented message: FIN=0 first, FIN=1 final
      LClient.SendFragment(1, TEncoding.UTF8.GetBytes('Hello, '), False);
      LClient.SendFragment(0, TEncoding.UTF8.GetBytes('world!'), True);

      Chk('Fragmented: reassembled within 1s',
          LEvt.WaitFor(1000) = wrSignaled);
      Chk('Fragmented: payload = Hello, world!',
          TEncoding.UTF8.GetString(LFragGot) = 'Hello, world!');
      Chk('Fragmented: IsText = True', LFragIsText);

      // ── Clean close ──
      LCloseCode   := 0;
      LCloseReason := '';
      LClient.OnClose :=
        procedure(ACode: Word; const AReason: string)
        begin
          LCloseCode   := ACode;
          LCloseReason := AReason;
          LEvt.SetEvent;
        end;

      LClient.Close(1000, 'bye');
      Chk('Close: IsConnected = False after Close', not LClient.IsConnected);

    finally
      LClient.Free;
    end;

  finally
    LEvt.Free;
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

var
  GServerHandler: TEchoHandler;

begin
  Randomize;
  GPass := 0; GFail := 0;
  Writeln('=== WebSocket Client Test ===');
  Writeln;

  GServer        := TIdTCPServer.Create(nil);
  GServerHandler := TEchoHandler.Create;
  try
    GServer.ContextClass := TEchoContext;
    GServer.OnExecute    := GServerHandler.Execute;
    GServer.DefaultPort  := SERVER_PORT;
    GServer.Active       := True;
    Chk('Echo server started on port ' + IntToStr(SERVER_PORT), GServer.Active);

    TestCodec;
    TestEchoServer;

    GServer.Active := False;
  finally
    GServerHandler.Free;
    GServer.Free;
  end;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
