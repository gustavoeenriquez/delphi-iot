program STOMPDemo;

{$APPTYPE CONSOLE}
{$R *.res}

{
  STOMP codec + in-process loopback test suite.

  Tests:
    1. Frame codec  — Encode / TryDecode, binary body with embedded NULLs,
                      incomplete frame detection.
    2. Loopback     — Connect, Subscribe, SendText, callback dispatch,
                      Unsubscribe, Disconnect, Reconnect, binary body roundtrip.
    3. Routing      — Two subscriptions on different destinations,
                      destination-based delivery, Unsubscribe isolation.

  The mock broker runs inside a TIdTCPServer on 127.0.0.1:62613.
  It routes SEND frames back to matching subscriptions on the same connection
  (loopback), enabling full client↔broker protocol testing with no external
  process.
}

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Generics.Collections,
  IdTCPServer,
  IdCustomTCPServer,
  IdTCPConnection,
  IdContext,
  IdYarn,
  STOMP.Types  in 'STOMP.Types.pas',
  STOMP.Client in 'STOMP.Client.pas';

const
  BROKER_PORT = 62613;

var
  GPass, GFail: Integer;
  GBroker:      TIdTCPServer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Mock broker ───────────────────────────────────────────────────────────────
//
// One TBrokerContext per client connection (created by TIdTCPServer).
// TBrokerHandler.Execute is the OnExecute handler: it reads one STOMP frame
// per call and dispatches it.  TIdTCPServer calls Execute in a loop until
// the connection closes.

type
  TBrokerContext = class(TIdServerContext)
  public
    Subs:   TList<TPair<string, string>>;  // (subId, destination)
    MsgSeq: Integer;
    constructor Create(AConnection: TIdTCPConnection; AYarn: TIdYarn;
                       AList: TIdContextThreadList = nil); override;
    destructor  Destroy; override;
  end;

constructor TBrokerContext.Create(AConnection: TIdTCPConnection; AYarn: TIdYarn;
                                   AList: TIdContextThreadList = nil);
begin
  inherited Create(AConnection, AYarn, AList);
  Subs   := TList<TPair<string, string>>.Create;
  MsgSeq := 0;
end;

destructor TBrokerContext.Destroy;
begin
  Subs.Free;
  inherited;
end;

type
  TBrokerHandler = class
  public
    procedure Execute(AContext: TIdContext);
  end;

procedure TBrokerHandler.Execute(AContext: TIdContext);
var
  LCtx:            TBrokerContext;
  LFrame, LResp:   TSTOMPFrame;
  LDest, LSubId:   string;
  I:               Integer;
begin
  LCtx   := TBrokerContext(AContext);
  LFrame := ReadSTOMPFrame(AContext.Connection.IOHandler);
  if LFrame = nil then Exit;
  try
    if (LFrame.Command = 'STOMP') or (LFrame.Command = 'CONNECT') then
    begin
      LResp := TSTOMPFrame.Create('CONNECTED');
      try
        LResp.SetHeader('version', '1.2');
        WriteSTOMPFrame(AContext.Connection.IOHandler, LResp);
      finally
        LResp.Free;
      end;
    end
    else if LFrame.Command = 'SUBSCRIBE' then
      LCtx.Subs.Add(TPair<string,string>.Create(
        LFrame.GetHeader('id'), LFrame.GetHeader('destination')))
    else if LFrame.Command = 'SEND' then
    begin
      LDest := LFrame.GetHeader('destination');
      Inc(LCtx.MsgSeq);
      for I := 0 to LCtx.Subs.Count - 1 do
        if LCtx.Subs[I].Value = LDest then
        begin
          LResp := TSTOMPFrame.Create('MESSAGE');
          try
            LResp.SetHeader('destination',  LDest);
            LResp.SetHeader('message-id',   'msg-' + IntToStr(LCtx.MsgSeq));
            LResp.SetHeader('subscription', LCtx.Subs[I].Key);
            if LFrame.HeaderExists('content-type') then
              LResp.SetHeader('content-type', LFrame.GetHeader('content-type'));
            LResp.Body := Copy(LFrame.Body);
            WriteSTOMPFrame(AContext.Connection.IOHandler, LResp);
          finally
            LResp.Free;
          end;
        end;
    end
    else if LFrame.Command = 'UNSUBSCRIBE' then
    begin
      LSubId := LFrame.GetHeader('id');
      for I := LCtx.Subs.Count - 1 downto 0 do
        if LCtx.Subs[I].Key = LSubId then
          LCtx.Subs.Delete(I);
    end
    else if LFrame.Command = 'DISCONNECT' then
    begin
      if LFrame.HeaderExists('receipt') then
      begin
        LResp := TSTOMPFrame.Create('RECEIPT');
        try
          LResp.SetHeader('receipt-id', LFrame.GetHeader('receipt'));
          WriteSTOMPFrame(AContext.Connection.IOHandler, LResp);
        finally
          LResp.Free;
        end;
      end;
      // Client closes the connection; do not call Disconnect here to avoid
      // racing with the client's own socket closure.
    end;
    // ACK / NACK: silently ignored by mock
  finally
    LFrame.Free;
  end;
end;

// ── Test 1: Frame codec ───────────────────────────────────────────────────────

procedure TestCodec;
var
  LFrame:  TSTOMPFrame;
  LBytes:  TBytes;
  LHdr:    TBytes;
  LOffset: Integer;
begin
  Writeln('--- Test 1: Frame codec ---');

  // Encode a STOMP/CONNECT frame and inspect the wire bytes
  LFrame := TSTOMPFrame.Create('STOMP');
  LFrame.SetHeader('accept-version', '1.2,1.1');
  LFrame.SetHeader('host', '/');
  LBytes := LFrame.Encode;
  LFrame.Free;

  Chk('Encode: first byte = 0x53 (S)',
      (Length(LBytes) > 0) and (LBytes[0] = Ord('S')));
  Chk('Encode: last byte = 0x00 (NULL)',
      (Length(LBytes) > 0) and (LBytes[High(LBytes)] = 0));
  Chk('Encode: accept-version header in wire bytes',
      Pos('accept-version:1.2,1.1', TEncoding.UTF8.GetString(LBytes)) > 0);

  // TryDecode a SEND frame with a text body
  LBytes := TEncoding.UTF8.GetBytes(
    'SEND'                       + #10 +
    'destination:/queue/t'       + #10 +
    'content-type:text/plain'    + #10 + #10 +
    'hello world');
  SetLength(LBytes, Length(LBytes) + 1);
  LBytes[High(LBytes)] := 0;  // NULL frame terminator
  LOffset := 0;
  LFrame  := nil;
  Chk('TryDecode SEND: returns True',
      TSTOMPFrame.TryDecode(LBytes, LOffset, LFrame));
  if Assigned(LFrame) then
  try
    Chk('TryDecode SEND: Command = SEND',
        LFrame.Command = 'SEND');
    Chk('TryDecode SEND: destination header = /queue/t',
        LFrame.GetHeader('destination') = '/queue/t');
    Chk('TryDecode SEND: body = hello world',
        TEncoding.UTF8.GetString(LFrame.Body) = 'hello world');
    Chk('TryDecode SEND: offset advanced to end of frame',
        LOffset = Length(LBytes));
  finally
    LFrame.Free;
  end
  else
    Chk('TryDecode SEND: returned False (unexpected)', False);

  // TryDecode with content-length — embedded NULL bytes must be preserved
  LHdr := TEncoding.UTF8.GetBytes(
    'SEND'                  + #10 +
    'destination:/bin'      + #10 +
    'content-length:5'      + #10 + #10);
  SetLength(LBytes, Length(LHdr) + 5 + 1);
  Move(LHdr[0], LBytes[0], Length(LHdr));
  LBytes[Length(LHdr)+0] := 1;
  LBytes[Length(LHdr)+1] := 0;  // embedded NULL — must not terminate frame early
  LBytes[Length(LHdr)+2] := 2;
  LBytes[Length(LHdr)+3] := 0;  // embedded NULL
  LBytes[Length(LHdr)+4] := 3;
  LBytes[Length(LHdr)+5] := 0;  // real frame terminator
  LOffset := 0;
  LFrame  := nil;
  if TSTOMPFrame.TryDecode(LBytes, LOffset, LFrame) then
  try
    Chk('TryDecode binary: body length = 5',
        Length(LFrame.Body) = 5);
    Chk('TryDecode binary: embedded NULL at body[1] preserved',
        LFrame.Body[1] = 0);
    Chk('TryDecode binary: offset past real NULL terminator',
        LOffset = Length(LBytes));
  finally
    LFrame.Free;
  end
  else
    Chk('TryDecode binary: returned False (unexpected)', False);

  // Incomplete frame (no NULL terminator) must return False with offset unchanged
  LBytes  := TEncoding.UTF8.GetBytes('SEND' + #10 + 'destination:/x' + #10);
  LOffset := 7;  // non-zero to verify it stays unchanged
  LFrame  := nil;
  Chk('TryDecode incomplete: returns False',
      not TSTOMPFrame.TryDecode(LBytes, LOffset, LFrame));
  Chk('TryDecode incomplete: offset unchanged on False',
      LOffset = 7);
end;

// ── Test 2: Client ↔ broker loopback ─────────────────────────────────────────

procedure TestLoopback;
var
  LClient:      TSTOMPClient;
  LEvent:       TEvent;
  LBody, LDest: string;
  LSubId:       string;
  LBinReceived: TBytes;
begin
  Writeln;
  Writeln('--- Test 2: Loopback ---');

  LEvent := TEvent.Create(nil, False, False, '');  // auto-reset
  try
    // ── Basic subscribe + send ──
    LClient := TSTOMPClient.Create;
    try
      LClient.Connect('127.0.0.1', BROKER_PORT);
      Chk('Connect: IsConnected = True', LClient.IsConnected);

      LSubId := LClient.Subscribe('/queue/test',
        procedure(const ADest, AMsgId: string; const ABody: TBytes; AFrame: TSTOMPFrame)
        begin
          LBody := TEncoding.UTF8.GetString(ABody);
          LDest := ADest;
          LEvent.SetEvent;
        end);
      Chk('Subscribe: returns sub-0', LSubId = 'sub-0');

      LClient.SendText('/queue/test', 'hello STOMP');
      Chk('Subscription callback fires within 1s',
          LEvent.WaitFor(1000) = wrSignaled);
      Chk('Received body = hello STOMP', LBody = 'hello STOMP');
      Chk('Received destination = /queue/test', LDest = '/queue/test');

      // After Unsubscribe, broker has no matching subscription → no delivery
      LClient.Unsubscribe(LSubId);
      LClient.SendText('/queue/test', 'after unsub');
      Chk('No callback after Unsubscribe',
          LEvent.WaitFor(300) = wrTimeout);

      LClient.Disconnect;
      Chk('Disconnect: IsConnected = False', not LClient.IsConnected);
    finally
      LClient.Free;
    end;

    // ── Reconnect with a new client ──
    LClient := TSTOMPClient.Create;
    try
      LClient.Connect('127.0.0.1', BROKER_PORT);
      Chk('Reconnect: IsConnected = True', LClient.IsConnected);
      LClient.Disconnect;
    finally
      LClient.Free;
    end;

    // ── Binary body roundtrip ──
    LClient := TSTOMPClient.Create;
    try
      LClient.Connect('127.0.0.1', BROKER_PORT);
      LClient.Subscribe('/queue/bin',
        procedure(const ADest, AMsgId: string; const ABody: TBytes; AFrame: TSTOMPFrame)
        begin
          LBinReceived := Copy(ABody);
          LEvent.SetEvent;
        end);
      LClient.Send('/queue/bin', TBytes.Create($DE, $AD, $BE, $EF));
      Chk('Binary body: received within 1s',
          LEvent.WaitFor(1000) = wrSignaled);
      Chk('Binary body: bytes preserved',
          (Length(LBinReceived) = 4) and
          (LBinReceived[0] = $DE) and (LBinReceived[3] = $EF));
      LClient.Disconnect;
    finally
      LClient.Free;
    end;
  finally
    LEvent.Free;
  end;
end;

// ── Test 3: Multi-subscription routing ───────────────────────────────────────

procedure TestRouting;
var
  LClient:        TSTOMPClient;
  LEvtA, LEvtB:  TEvent;
  LSubA:          string;
  LBodyA, LBodyB: string;
begin
  Writeln;
  Writeln('--- Test 3: Routing ---');

  LEvtA := TEvent.Create(nil, False, False, '');
  LEvtB := TEvent.Create(nil, False, False, '');
  try
    LClient := TSTOMPClient.Create;
    try
      LClient.Connect('127.0.0.1', BROKER_PORT);

      LSubA := LClient.Subscribe('/queue/a',
        procedure(const ADest, AMsgId: string; const ABody: TBytes; AFrame: TSTOMPFrame)
        begin
          LBodyA := TEncoding.UTF8.GetString(ABody);
          LEvtA.SetEvent;
        end);

      LClient.Subscribe('/queue/b',
        procedure(const ADest, AMsgId: string; const ABody: TBytes; AFrame: TSTOMPFrame)
        begin
          LBodyB := TEncoding.UTF8.GetString(ABody);
          LEvtB.SetEvent;
        end);

      // Send to /queue/a — only sub-A must fire
      LClient.SendText('/queue/a', 'msg-a');
      Chk('Route /queue/a: sub-A fires within 1s',
          LEvtA.WaitFor(1000) = wrSignaled);
      Chk('Route /queue/a: body = msg-a',          LBodyA = 'msg-a');
      Chk('Route /queue/a: sub-B remains silent',   LEvtB.WaitFor(200) = wrTimeout);

      // Send to /queue/b — only sub-B must fire
      LClient.SendText('/queue/b', 'msg-b');
      Chk('Route /queue/b: sub-B fires within 1s',
          LEvtB.WaitFor(1000) = wrSignaled);
      Chk('Route /queue/b: body = msg-b',           LBodyB = 'msg-b');

      // Unsubscribe sub-A — /queue/a delivery must stop
      LClient.Unsubscribe(LSubA);
      LEvtA.ResetEvent;
      LClient.SendText('/queue/a', 'after-unsub');
      Chk('After Unsubscribe: sub-A silent',         LEvtA.WaitFor(300) = wrTimeout);

      LClient.Disconnect;
    finally
      LClient.Free;
    end;
  finally
    LEvtA.Free;
    LEvtB.Free;
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

var
  GBrokerHandler: TBrokerHandler;

begin
  GPass := 0; GFail := 0;
  Writeln('=== STOMP Client Test ===');
  Writeln;

  GBroker        := TIdTCPServer.Create(nil);
  GBrokerHandler := TBrokerHandler.Create;
  try
    GBroker.ContextClass := TBrokerContext;
    GBroker.OnExecute    := GBrokerHandler.Execute;
    GBroker.DefaultPort  := BROKER_PORT;
    GBroker.Active       := True;
    Chk('Broker started on port ' + IntToStr(BROKER_PORT), GBroker.Active);

    TestCodec;
    TestLoopback;
    TestRouting;

    GBroker.Active := False;
  finally
    GBrokerHandler.Free;
    GBroker.Free;
  end;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
