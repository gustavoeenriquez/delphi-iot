program CoAPDemo;

{$APPTYPE CONSOLE}
{$R *.res}

{
  CoAP library self-test (loopback — client + server in the same process).

  Tests:
    1.  Codec round-trip (no network)
    2.  CON GET  /hello  → 2.05 Content "Hello"
    3.  CON POST /echo   → 2.01 Created, payload echoed back
    4.  CON PUT  /value  → 2.04 Changed
    5.  CON DELETE /value → 2.02 Deleted
    6.  CON GET  /missing → 4.04 Not Found  (error path)
    7.  NON GET  /hello  → fire-and-forget, no exception
    8.  Option encode/decode — Uri-Path with each extension form
}

uses
  System.SysUtils,
  System.Threading,
  CoAP.Types    in 'CoAP.Types.pas',
  CoAP.Codec    in 'CoAP.Codec.pas',
  CoAP.Client   in 'CoAP.Client.pas',
  CoAP.Server   in 'CoAP.Server.pas';

const
  TEST_PORT = 5683;

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean); overload;
begin
  if APass then
  begin
    Writeln('  [PASS] ', ALabel);
    Inc(GPass);
  end
  else
  begin
    Writeln('  [FAIL] ', ALabel);
    Inc(GFail);
  end;
end;

procedure ChkCode(const ALabel: string; AGot, AExp: Byte);
begin
  Chk(Format('%s  got=%s  exp=%s',
        [ALabel, CoAPCodeString(AGot), CoAPCodeString(AExp)]),
      AGot = AExp);
end;

// ── Test 1: Codec round-trip ──────────────────────────────────────────────────

procedure TestCodec;
var
  LMsg, LOut: TCoAPMessage;
  LBytes:     TBytes;
begin
  Writeln('--- Codec round-trip ---');

  LMsg.Version     := 1;
  LMsg.MessageType := cmtCON;
  LMsg.Code        := COAP_GET;
  LMsg.MessageID   := $1234;
  SetLength(LMsg.Token, 4);
  LMsg.Token[0] := $DE; LMsg.Token[1] := $AD;
  LMsg.Token[2] := $BE; LMsg.Token[3] := $EF;
  SetLength(LMsg.Options, 0);
  SetLength(LMsg.Payload, 0);
  LMsg.SetUriPath('sensors/temperature');

  LBytes := TCoAPCodec.Encode(LMsg);
  LOut   := TCoAPCodec.Decode(LBytes);

  Chk('Version=1',         LOut.Version = 1);
  Chk('Type=CON',          LOut.MessageType = cmtCON);
  Chk('Code=GET',          LOut.Code = COAP_GET);
  Chk('MessageID=$1234',   LOut.MessageID = $1234);
  Chk('Token roundtrip',   (Length(LOut.Token) = 4) and
                            (LOut.Token[0] = $DE) and (LOut.Token[3] = $EF));
  Chk('UriPath roundtrip', LOut.UriPath = 'sensors/temperature');

  // Two-segment path → 2 Uri-Path options
  Chk('Option count = 2',  Length(LOut.Options) = 2);

  // Round-trip with payload + Content-Format
  LMsg.SetPayloadStr('{"t":22}');
  LMsg.AddOptionUInt(Word(conContentFormat), Ord(ccfAppJSON));
  LBytes := TCoAPCodec.Encode(LMsg);
  LOut   := TCoAPCodec.Decode(LBytes);
  Chk('PayloadStr roundtrip',     LOut.PayloadStr = '{"t":22}');
  Chk('ContentFormat=JSON',       LOut.ContentFormat = Ord(ccfAppJSON));

  // Empty ACK
  LOut := TCoAPCodec.MakeEmptyAck(LMsg);
  LBytes := TCoAPCodec.Encode(LOut);
  LOut   := TCoAPCodec.Decode(LBytes);
  Chk('EmptyAck Code=0.00',       LOut.Code = COAP_EMPTY);
  Chk('EmptyAck Type=ACK',        LOut.MessageType = cmtACK);
  Chk('EmptyAck token empty',     Length(LOut.Token) = 0);
end;

// ── Tests 2-7: loopback client/server ────────────────────────────────────────

procedure TestNetwork;
var
  Server: TCoAPServer;
  Client: TCoAPClient;
  Resp:   TCoAPMessage;
  LValue: string;
begin
  LValue := 'initial';

  Server := TCoAPServer.Create;
  try
    Server.AddResource('hello',
      procedure(const AReq: TCoAPMessage; var AResp: TCoAPMessage)
      begin
        AResp.Code := COAP_CONTENT;
        AResp.SetPayloadStr('Hello');
        AResp.AddOptionUInt(Word(conContentFormat), Ord(ccfTextPlain));
      end);

    Server.AddResource('echo',
      procedure(const AReq: TCoAPMessage; var AResp: TCoAPMessage)
      begin
        AResp.Code    := COAP_CREATED;
        AResp.Payload := AReq.Payload;
      end);

    Server.AddResource('value',
      procedure(const AReq: TCoAPMessage; var AResp: TCoAPMessage)
      begin
        case AReq.Code of
          COAP_PUT:
          begin
            LValue := AReq.PayloadStr;
            AResp.Code := COAP_CHANGED;
          end;
          COAP_DELETE:
          begin
            LValue := '';
            AResp.Code := COAP_DELETED;
          end;
        else
          AResp.Code := COAP_METHOD_NOT_ALLOWED;
        end;
      end);

    Server.Start(TEST_PORT);

    Client := TCoAPClient.Create;
    try
      Client.Host       := '127.0.0.1';
      Client.Port       := TEST_PORT;
      Client.AckTimeout := 500;   // short timeout for loopback

      // Test 2: CON GET /hello
      Writeln;
      Writeln('--- CON GET /hello ---');
      Resp := Client.Get('hello');
      ChkCode('Response code', Resp.Code, COAP_CONTENT);
      Chk('Payload = "Hello"',   Resp.PayloadStr = 'Hello');
      Chk('Type = ACK',          Resp.MessageType = cmtACK);
      Chk('ContentFormat = text', Resp.ContentFormat = Ord(ccfTextPlain));

      // Test 3: CON POST /echo
      Writeln;
      Writeln('--- CON POST /echo ---');
      Resp := Client.Post('echo', TEncoding.UTF8.GetBytes('ping'),
                          Ord(ccfTextPlain));
      ChkCode('Response code', Resp.Code, COAP_CREATED);
      Chk('Echoed payload',      Resp.PayloadStr = 'ping');

      // Test 4: CON PUT /value
      Writeln;
      Writeln('--- CON PUT /value ---');
      Resp := Client.Put('value', TEncoding.UTF8.GetBytes('42'));
      ChkCode('Response code', Resp.Code, COAP_CHANGED);
      Chk('Server value updated', LValue = '42');

      // Test 5: CON DELETE /value
      Writeln;
      Writeln('--- CON DELETE /value ---');
      Resp := Client.Delete('value');
      ChkCode('Response code', Resp.Code, COAP_DELETED);
      Chk('Server value cleared', LValue = '');

      // Test 6: unknown resource → 4.04
      Writeln;
      Writeln('--- CON GET /missing → 4.04 ---');
      Resp := Client.Get('missing');
      ChkCode('Response code', Resp.Code, COAP_NOT_FOUND);

      // Test 7: NON GET — just verify no exception
      Writeln;
      Writeln('--- NON GET /hello (fire-and-forget) ---');
      try
        Client.Get('hello', {AConfirmable=}False);
        Chk('NON send no exception', True);
      except
        on E: Exception do
          Chk('NON send no exception  (' + E.Message + ')', False);
      end;

    finally
      Client.Free;
    end;
  finally
    Server.Stop;
    Server.Free;
  end;
end;

// ── Test 8: option extended encoding ─────────────────────────────────────────

procedure TestOptionEncoding;
var
  LMsg, LOut: TCoAPMessage;
  LBytes:     TBytes;
  I:          Integer;
  LPath:      string;
begin
  Writeln;
  Writeln('--- Option extended encoding ---');

  // Uri-Path option number = 11; with previous = 0, delta = 11 (fits nibble)
  // Add a second option with delta > 12 from the first: use conProxyUri(35)
  // delta = 35-11 = 24 → nibble=13, extended byte = 24-13 = 11
  LMsg := Default(TCoAPMessage);
  LMsg.Version     := 1;
  LMsg.MessageType := cmtNON;
  LMsg.Code        := COAP_GET;
  LMsg.MessageID   := $0001;
  SetLength(LMsg.Token, 0);
  SetLength(LMsg.Options, 0);
  SetLength(LMsg.Payload, 0);
  LMsg.SetUriPath('a');
  LMsg.AddOptionUInt(Word(conProxyUri), 0);  // delta = 35-11 = 24 → ext byte

  LBytes := TCoAPCodec.Encode(LMsg);
  LOut   := TCoAPCodec.Decode(LBytes);
  Chk('Delta=24 decoded (conProxyUri)',
      (Length(LOut.Options) >= 2) and
      (LOut.Options[1].Number = Word(conProxyUri)));

  // Long option value (> 12 bytes) → length extended byte
  LMsg := Default(TCoAPMessage);
  LMsg.Version     := 1;
  LMsg.MessageType := cmtNON;
  LMsg.Code        := COAP_GET;
  LMsg.MessageID   := $0002;
  SetLength(LMsg.Token, 0);
  SetLength(LMsg.Options, 0);
  SetLength(LMsg.Payload, 0);
  LPath := '';
  for I := 1 to 20 do LPath := LPath + 'x';  // 20-char single segment → len ext
  LMsg.SetUriPath(LPath);
  LBytes := TCoAPCodec.Encode(LMsg);
  LOut   := TCoAPCodec.Decode(LBytes);
  Chk('Value len=20 (ext byte) decoded', LOut.UriPath = LPath);
end;

begin
  Randomize;
  GPass := 0; GFail := 0;
  Writeln('=== CoAP Library Test ===');
  Writeln;

  TestCodec;
  TestNetwork;
  TestOptionEncoding;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
