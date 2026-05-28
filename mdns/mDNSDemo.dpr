program mDNSDemo;

{$APPTYPE CONSOLE}
{$R *.res}

(*
  mDNS.Types + mDNS.Client test suite.

  Tests:
    1. Name codec      — AppendDNSName / ReadDNSName, pointer decompression
    2. Record codec    — A, PTR, TXT, SRV encode/decode roundtrip
    3. Message codec   — query + response encode/decode roundtrip
    4. DNS-SD helpers  — BuildBrowseQuery, BuildAnnounce, ParseServiceFromMsg
    5. Functional      — TmDNSResponder + TmDNSBrowser in-process (unicast loopback)
*)

uses
  System.SysUtils,
  System.Math,
  mDNS.Types  in 'mDNS.Types.pas',
  mDNS.Client in 'mDNS.Client.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Test 1: Name codec ────────────────────────────────────────────────────────

procedure TestNameCodec;
var B: TBytes; O: Integer; S: string;
begin
  Writeln('--- Test 1: Name Codec ---');

  // Empty name → single null byte
  B := nil; AppendDNSName(B, '');
  Chk('Empty name length = 1', Length(B) = 1);
  Chk('Empty name = 00',       B[0] = 0);

  // Single label "local" → 05 6c 6f 63 61 6c 00
  B := nil; AppendDNSName(B, 'local');
  Chk('Single label length = 7',  Length(B) = 7);
  Chk('Single label prefix = 05', B[0] = 5);
  Chk('Single label terminator',  B[6] = 0);

  // Multi-label "_http._tcp.local"
  B := nil; AppendDNSName(B, '_http._tcp.local');
  // [5]_http[4]_tcp[5]local[0] = 1+5+1+4+1+5+1 = 18
  Chk('Multi-label length = 18',   Length(B) = 18);
  Chk('Multi-label [0] = 5',       B[0] = 5);
  Chk('Multi-label [6] = 4',       B[6] = 4);
  Chk('Multi-label [11] = 5',      B[11] = 5);
  Chk('Multi-label terminator',    B[17] = 0);

  // Round-trip basic
  B := nil; AppendDNSName(B, '_mqtt._tcp.local');
  O := 0; S := ReadDNSName(B, O);
  Chk('RT name value',         S = '_mqtt._tcp.local');
  Chk('RT name offset at end', O = Length(B));

  // Decode with compression pointer
  // Packet: [_http._tcp.local.] at offset 0, then pointer $C000 at offset 18
  B := nil;
  AppendDNSName(B, '_http._tcp.local');  // offset 0..17
  // Append a pointer to offset 0: $C0 $00
  SetLength(B, Length(B) + 2);
  B[18] := $C0; B[19] := $00;
  O := 18; S := ReadDNSName(B, O);
  Chk('Pointer decompression value',  S = '_http._tcp.local');
  Chk('Pointer decompression offset', O = 20);  // advanced past 2-byte pointer

  // ReadDNSName advances O past the terminating null on a normal name
  B := nil; AppendDNSName(B, 'esp32.local');
  O := 0; ReadDNSName(B, O);
  Chk('O past null', O = Length(B));
end;

// ── Test 2: Record codec ──────────────────────────────────────────────────────

procedure TestRecordCodec;
var
  Msg, Dec: TDNSMessage;
  AR, PR, TR, SR: TDNSRecord;
begin
  Writeln;
  Writeln('--- Test 2: Record Codec ---');

  // A record roundtrip
  AR := Default(TDNSRecord);
  AR.Name := 'esp32.local'; AR.RType := DNS_TYPE_A;
  AR.RClass := DNS_CLASS_IN; AR.TTL := 120; AR.IPv4 := '192.168.1.42';

  Msg := Default(TDNSMessage);
  Msg.Flags   := DNS_FLAG_QR or DNS_FLAG_AA;
  Msg.Answers := [AR];
  Dec := DecodeDNSMessage(EncodeDNSMessage(Msg));
  Chk('A record count = 1',         Length(Dec.Answers) = 1);
  Chk('A record name',              Dec.Answers[0].Name   = 'esp32.local');
  Chk('A record type = 1',         Dec.Answers[0].RType  = DNS_TYPE_A);
  Chk('A record TTL = 120',        Dec.Answers[0].TTL    = 120);
  Chk('A record IPv4',             Dec.Answers[0].IPv4   = '192.168.1.42');

  // PTR record roundtrip
  PR := Default(TDNSRecord);
  PR.Name := '_mqtt._tcp.local'; PR.RType := DNS_TYPE_PTR;
  PR.RClass := DNS_CLASS_IN; PR.TTL := 4500;
  PR.PtrName := 'Broker._mqtt._tcp.local';

  Msg.Answers := [PR];
  Dec := DecodeDNSMessage(EncodeDNSMessage(Msg));
  Chk('PTR record name',     Dec.Answers[0].Name    = '_mqtt._tcp.local');
  Chk('PTR record PtrName',  Dec.Answers[0].PtrName = 'Broker._mqtt._tcp.local');
  Chk('PTR record type = 12', Dec.Answers[0].RType  = DNS_TYPE_PTR);

  // TXT record roundtrip (2 entries)
  TR := Default(TDNSRecord);
  TR.Name := 'Broker._mqtt._tcp.local'; TR.RType := DNS_TYPE_TXT;
  TR.RClass := DNS_CLASS_IN or DNS_CACHE_FLUSH; TR.TTL := 4500;
  TR.TXTEntries := TArray<string>.Create('version=3.1.1', 'tls=false');

  Msg.Answers := [TR];
  Dec := DecodeDNSMessage(EncodeDNSMessage(Msg));
  Chk('TXT record entry count = 2',  Length(Dec.Answers[0].TXTEntries) = 2);
  Chk('TXT entry[0]',                Dec.Answers[0].TXTEntries[0] = 'version=3.1.1');
  Chk('TXT entry[1]',                Dec.Answers[0].TXTEntries[1] = 'tls=false');

  // SRV record roundtrip
  SR := Default(TDNSRecord);
  SR.Name := 'Broker._mqtt._tcp.local'; SR.RType := DNS_TYPE_SRV;
  SR.RClass := DNS_CLASS_IN or DNS_CACHE_FLUSH; SR.TTL := 4500;
  SR.Priority := 0; SR.Weight := 0; SR.Port := 1883; SR.Target := 'broker.local';

  Msg.Answers := [SR];
  Dec := DecodeDNSMessage(EncodeDNSMessage(Msg));
  Chk('SRV record port = 1883',     Dec.Answers[0].Port   = 1883);
  Chk('SRV record target',          Dec.Answers[0].Target = 'broker.local');
  Chk('SRV record priority = 0',   Dec.Answers[0].Priority = 0);
end;

// ── Test 3: Message codec ─────────────────────────────────────────────────────

procedure TestMessageCodec;
var Msg, Dec: TDNSMessage; B: TBytes;
begin
  Writeln;
  Writeln('--- Test 3: Message Codec ---');

  // Query message
  Msg := Default(TDNSMessage);
  Msg.ID := $1234; Msg.Flags := 0;
  Msg.Questions := [Default(TDNSQuestion)];
  Msg.Questions[0].Name   := '_http._tcp.local';
  Msg.Questions[0].QType  := DNS_TYPE_PTR;
  Msg.Questions[0].QClass := DNS_CLASS_IN;

  B   := EncodeDNSMessage(Msg);
  Dec := DecodeDNSMessage(B);
  Chk('Query ID = $1234',       Dec.ID = $1234);
  Chk('Query flags = 0',        Dec.Flags = 0);
  Chk('Query QDCOUNT = 1',      Length(Dec.Questions) = 1);
  Chk('Query ANCOUNT = 0',      Length(Dec.Answers) = 0);
  Chk('Query question name',    Dec.Questions[0].Name = '_http._tcp.local');
  Chk('Query question type PTR', Dec.Questions[0].QType = DNS_TYPE_PTR);

  // Header bytes: ID=1234, Flags=0000, QD=0001, AN=0000, NS=0000, AR=0000
  Chk('Wire ID byte[0]',  B[0] = $12);
  Chk('Wire ID byte[1]',  B[1] = $34);
  Chk('Wire QD byte[4]',  B[4] = $00);
  Chk('Wire QD byte[5]',  B[5] = $01);

  // Response with multiple record sections
  Msg := Default(TDNSMessage);
  Msg.Flags := DNS_FLAG_QR or DNS_FLAG_AA;
  var LPtr := Default(TDNSRecord);
  LPtr.Name    := '_coap._udp.local'; LPtr.RType := DNS_TYPE_PTR;
  LPtr.RClass  := DNS_CLASS_IN; LPtr.TTL := 4500;
  LPtr.PtrName := 'Sensor._coap._udp.local';
  var LA := Default(TDNSRecord);
  LA.Name  := 'sensor.local'; LA.RType := DNS_TYPE_A;
  LA.RClass := DNS_CLASS_IN or DNS_CACHE_FLUSH; LA.TTL := 120;
  LA.IPv4  := '10.0.0.1';
  Msg.Answers    := [LPtr];
  Msg.Additional := [LA];

  Dec := DecodeDNSMessage(EncodeDNSMessage(Msg));
  Chk('Response QR flag',             (Dec.Flags and DNS_FLAG_QR) <> 0);
  Chk('Response AA flag',             (Dec.Flags and DNS_FLAG_AA) <> 0);
  Chk('Response answer count = 1',    Length(Dec.Answers) = 1);
  Chk('Response additional count = 1', Length(Dec.Additional) = 1);
  Chk('Response additional IPv4',     Dec.Additional[0].IPv4 = '10.0.0.1');
end;

// ── Test 4: DNS-SD helpers ────────────────────────────────────────────────────

procedure TestDNSSD;
var
  B:   TBytes;
  Dec: TDNSMessage;
  Svc: TServiceInfo;
  Svcs: TArray<TServiceInfo>;
begin
  Writeln;
  Writeln('--- Test 4: DNS-SD Helpers ---');

  // BuildBrowseQuery
  B   := BuildBrowseQuery('_mqtt._tcp');
  Dec := DecodeDNSMessage(B);
  Chk('BrowseQuery: flags = 0',          Dec.Flags = 0);
  Chk('BrowseQuery: 1 question',         Length(Dec.Questions) = 1);
  Chk('BrowseQuery: name includes type', Dec.Questions[0].Name = '_mqtt._tcp.local');
  Chk('BrowseQuery: QType = PTR',        Dec.Questions[0].QType = DNS_TYPE_PTR);
  Chk('BrowseQuery: QClass = IN',        Dec.Questions[0].QClass = DNS_CLASS_IN);

  // BuildAnnounce
  Svc.InstanceName := 'ESP32 Broker';
  Svc.ServiceType  := '_mqtt._tcp';
  Svc.Domain       := 'local';
  Svc.HostName     := 'esp32.local';
  Svc.Port         := 1883;
  Svc.TXTEntries   := TArray<string>.Create('version=3.1.1', 'tls=false');
  Svc.IPv4         := '192.168.1.10';

  B   := BuildAnnounce(Svc);
  Dec := DecodeDNSMessage(B);
  Chk('Announce: QR flag set',        (Dec.Flags and DNS_FLAG_QR) <> 0);
  Chk('Announce: AA flag set',        (Dec.Flags and DNS_FLAG_AA) <> 0);
  Chk('Announce: 3 answers',          Length(Dec.Answers) = 3);
  Chk('Announce: 1 additional',       Length(Dec.Additional) = 1);

  // Answer[0] = PTR
  Chk('Announce PTR type',            Dec.Answers[0].RType = DNS_TYPE_PTR);
  Chk('Announce PTR name',            Dec.Answers[0].Name = '_mqtt._tcp.local');
  Chk('Announce PTR ptr',             Dec.Answers[0].PtrName = 'ESP32 Broker._mqtt._tcp.local');

  // Answer[1] = SRV
  Chk('Announce SRV type',            Dec.Answers[1].RType = DNS_TYPE_SRV);
  Chk('Announce SRV port = 1883',    Dec.Answers[1].Port = 1883);
  Chk('Announce SRV target',         Dec.Answers[1].Target = 'esp32.local');

  // Answer[2] = TXT
  Chk('Announce TXT type',            Dec.Answers[2].RType = DNS_TYPE_TXT);
  Chk('Announce TXT count = 2',      Length(Dec.Answers[2].TXTEntries) = 2);
  Chk('Announce TXT[0]',             Dec.Answers[2].TXTEntries[0] = 'version=3.1.1');

  // Additional[0] = A
  Chk('Announce A type',              Dec.Additional[0].RType = DNS_TYPE_A);
  Chk('Announce A host',             Dec.Additional[0].Name = 'esp32.local');
  Chk('Announce A IPv4',             Dec.Additional[0].IPv4 = '192.168.1.10');

  // ParseServiceFromMsg
  Svcs := ParseServiceFromMsg(Dec);
  Chk('ParseService count = 1',       Length(Svcs) = 1);
  Chk('ParseService instance',        Svcs[0].InstanceName = 'ESP32 Broker');
  Chk('ParseService type',            Svcs[0].ServiceType  = '_mqtt._tcp');
  Chk('ParseService domain',          Svcs[0].Domain       = 'local');
  Chk('ParseService port = 1883',    Svcs[0].Port         = 1883);
  Chk('ParseService host',           Svcs[0].HostName     = 'esp32.local');
  Chk('ParseService IPv4',           Svcs[0].IPv4         = '192.168.1.10');
  Chk('ParseService TXT count = 2',  Length(Svcs[0].TXTEntries) = 2);
end;

// ── Test 5: Functional (in-process loopback) ──────────────────────────────────

procedure TestFunctional;
const
  TEST_PORT = 15353;
var
  Svc:       TServiceInfo;
  Responder: TmDNSResponder;
  Browser:   TmDNSBrowser;
  Found:     TArray<TServiceInfo>;
begin
  Writeln;
  Writeln('--- Test 5: Functional (loopback) ---');

  Svc.InstanceName := 'Test Device';
  Svc.ServiceType  := '_http._tcp';
  Svc.Domain       := 'local';
  Svc.HostName     := 'testdevice.local';
  Svc.Port         := 8080;
  Svc.TXTEntries   := TArray<string>.Create('path=/api', 'secure=false');
  Svc.IPv4         := '127.0.0.1';

  Responder := TmDNSResponder.Create(Svc);
  Browser   := TmDNSBrowser.Create;
  try
    Responder.Start(TEST_PORT, '127.0.0.1');
    Sleep(50);   // let listener start

    Found := Browser.Browse('_http._tcp', 1000, '127.0.0.1', TEST_PORT);

    Chk('Found 1 service',          Length(Found) = 1);
    if Length(Found) > 0 then begin
      Chk('Found instance name',    Found[0].InstanceName = 'Test Device');
      Chk('Found service type',     Found[0].ServiceType  = '_http._tcp');
      Chk('Found port = 8080',     Found[0].Port         = 8080);
      Chk('Found host',            Found[0].HostName     = 'testdevice.local');
      Chk('Found IPv4',            Found[0].IPv4         = '127.0.0.1');
    end else begin
      Chk('(skipped: no service found)', False);
      Chk('(skipped)', False);
      Chk('(skipped)', False);
      Chk('(skipped)', False);
    end;
  finally
    Responder.Stop;
    Responder.Free;
    Browser.Free;
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== mDNS / DNS-SD Test ===');
  Writeln;

  TestNameCodec;
  TestRecordCodec;
  TestMessageCodec;
  TestDNSSD;
  TestFunctional;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then begin
    Write('Press Enter...'); Readln;
  end;
end.
