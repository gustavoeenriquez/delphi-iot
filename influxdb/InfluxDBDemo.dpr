program InfluxDBDemo;

{$APPTYPE CONSOLE}
{$R *.res}

{
  InfluxDB client self-test — no server required.

  All tests exercise TInfluxPoint / TInfluxBatch line protocol building
  and TInfluxDBClient URL construction.  HTTP writes are not tested here
  (use a real InfluxDB instance for integration testing).

  Tests:
    1. Line protocol — float / int / bool / string field types
    2. Escaping — measurement, tag, field special characters
    3. Tags — multiple tags sorted alphabetically
    4. Timestamp — present / absent
    5. Batch — accumulation, LF separator, clear
    6. URL building — v1 / v2 / HTTPS / precision variants
    7. Edge cases — no-field error, NowSeconds > 0
}

uses
  System.SysUtils,
  InfluxDB.LineProtocol  in 'InfluxDB.LineProtocol.pas',
  InfluxDB.Client        in 'InfluxDB.Client.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Test 1: Field types ───────────────────────────────────────────────────────

procedure TestFieldTypes;
var
  P: TInfluxPoint;
begin
  Writeln('--- Test 1: Field types ---');

  // Float
  P := TInfluxPoint.Create('temp').FieldFloat('value', 23.5);
  Chk('Float field → value=23.5',
      P.Build = 'temp value=23.5');
  P.Free;

  // Integer (i suffix)
  P := TInfluxPoint.Create('requests').FieldInt('count', 1024);
  Chk('Int field → count=1024i',
      P.Build = 'requests count=1024i');
  P.Free;

  // Negative integer
  P := TInfluxPoint.Create('delta').FieldInt('v', -7);
  Chk('Negative int → v=-7i',
      P.Build = 'delta v=-7i');
  P.Free;

  // Boolean true
  P := TInfluxPoint.Create('status').FieldBool('active', True);
  Chk('Bool true → active=true',
      P.Build = 'status active=true');
  P.Free;

  // Boolean false
  P := TInfluxPoint.Create('status').FieldBool('alarm', False);
  Chk('Bool false → alarm=false',
      P.Build = 'status alarm=false');
  P.Free;

  // String field
  P := TInfluxPoint.Create('events').FieldStr('msg', 'hello world');
  Chk('String field → msg="hello world"',
      P.Build = 'events msg="hello world"');
  P.Free;

  // Float always uses '.' not ','
  P := TInfluxPoint.Create('x').FieldFloat('v', 1.5);
  Chk('Float decimal separator = dot',
      Pos(',', P.Build) = 0);
  P.Free;

  // Multiple fields
  P := TInfluxPoint.Create('cpu')
         .FieldFloat('usage', 0.75)
         .FieldInt('cores', 4)
         .FieldBool('throttled', False);
  Chk('Multiple fields comma-separated',
      P.Build = 'cpu usage=0.75,cores=4i,throttled=false');
  P.Free;
end;

// ── Test 2: Escaping ──────────────────────────────────────────────────────────

procedure TestEscaping;
var
  P: TInfluxPoint;
begin
  Writeln;
  Writeln('--- Test 2: Escaping ---');

  // Measurement: space → '\ '
  P := TInfluxPoint.Create('cpu load').FieldFloat('v', 1.0);
  Chk('Measurement space → "cpu\ load"',
      P.Build.StartsWith('cpu\ load'));
  P.Free;

  // Measurement: comma → '\,'
  P := TInfluxPoint.Create('a,b').FieldFloat('v', 1.0);
  Chk('Measurement comma → "a\,b"',
      P.Build.StartsWith('a\,b'));
  P.Free;

  // Tag key: equals → '\='
  P := TInfluxPoint.Create('m').Tag('k=1', 'val').FieldFloat('v', 1.0);
  Chk('Tag key equals → "k\=1"',
      Pos('k\=1', P.Build) > 0);
  P.Free;

  // Tag value: comma → '\,'
  P := TInfluxPoint.Create('m').Tag('k', 'a,b').FieldFloat('v', 1.0);
  Chk('Tag value comma → "a\,b"',
      Pos('a\,b', P.Build) > 0);
  P.Free;

  // Tag value: space → '\ '
  P := TInfluxPoint.Create('m').Tag('k', 'us west').FieldFloat('v', 1.0);
  Chk('Tag value space → "us\ west"',
      Pos('us\ west', P.Build) > 0);
  P.Free;

  // Field string: double-quote escaped
  P := TInfluxPoint.Create('m').FieldStr('s', 'say "hi"');
  Chk('String double-quote escaped',
      Pos('\"hi\"', P.Build) > 0);
  P.Free;

  // Field string: backslash escaped
  P := TInfluxPoint.Create('m').FieldStr('s', 'C:\path');
  Chk('String backslash escaped',
      Pos('C:\\path', P.Build) > 0);
  P.Free;
end;

// ── Test 3: Tags sorted ───────────────────────────────────────────────────────

procedure TestTagsSorted;
var
  P:    TInfluxPoint;
  Line: string;
begin
  Writeln;
  Writeln('--- Test 3: Tags sorted alphabetically ---');

  // Add tags out of order: region before host — Build should produce host,region
  P := TInfluxPoint.Create('cpu')
         .Tag('region', 'us-east')
         .Tag('host', 'server01')
         .FieldFloat('v', 0.5);
  Line := P.Build;
  P.Free;

  Chk('Tags sorted: host before region',
      Pos(',host=', Line) < Pos(',region=', Line));
  Chk('Both tags present',
      (Pos('host=server01', Line) > 0) and (Pos('region=us-east', Line) > 0));
end;

// ── Test 4: Timestamp ─────────────────────────────────────────────────────────

procedure TestTimestamp;
var
  P: TInfluxPoint;
begin
  Writeln;
  Writeln('--- Test 4: Timestamp ---');

  // Fixed timestamp
  P := TInfluxPoint.Create('temp').FieldFloat('v', 22.0).Timestamp(1716825600);
  Chk('Timestamp appended',
      P.Build = 'temp v=22 1716825600');
  P.Free;

  // No timestamp — line ends after fields (no trailing space)
  P := TInfluxPoint.Create('temp').FieldFloat('v', 22.0);
  Chk('No timestamp — no trailing space',
      P.Build = 'temp v=22');
  P.Free;

  // TimestampNow — value > 0
  P := TInfluxPoint.Create('x').FieldInt('v', 1).TimestampNow(ipSeconds);
  Chk('TimestampNow(ipSeconds) > 0',
      TInfluxPoint.NowSeconds > 0);
  P.Free;
end;

// ── Test 5: Batch ─────────────────────────────────────────────────────────────

procedure TestBatch;
var
  Batch: TInfluxBatch;
  Built: string;
begin
  Writeln;
  Writeln('--- Test 5: Batch ---');

  Batch := TInfluxBatch.Create;
  try
    Batch.Add(TInfluxPoint.Create('temp').Tag('s','A').FieldFloat('v', 23.5));
    Batch.Add(TInfluxPoint.Create('temp').Tag('s','B').FieldFloat('v', 24.1));

    Chk('Batch.Count = 2', Batch.Count = 2);

    Built := Batch.Build;
    // Two lines separated by LF (#10)
    Chk('LF separator between lines',  Pos(#10, Built) > 0);
    Chk('No CRLF',                     Pos(#13, Built) = 0);
    Chk('Line 1 contains s=A',         Pos('s=A', Built) > 0);
    Chk('Line 2 contains s=B',         Pos('s=B', Built) > 0);

    Batch.Clear;
    Chk('Clear resets Count to 0', Batch.Count = 0);
  finally
    Batch.Free;
  end;
end;

// ── Test 6: URL building ──────────────────────────────────────────────────────

procedure TestURLBuilding;
var
  C: TInfluxDBClient;
begin
  Writeln;
  Writeln('--- Test 6: URL building ---');

  // InfluxDB 1.x — precision=s
  C := TInfluxDBClient.CreateV1('localhost', 8086, 'sensors');
  try
    Chk('V1 URL precision=s',
        C.WriteURL(ipSeconds) =
        'http://localhost:8086/write?db=sensors&precision=s');
    Chk('V1 URL precision=ms',
        C.WriteURL(ipMilliseconds) =
        'http://localhost:8086/write?db=sensors&precision=ms');
  finally
    C.Free;
  end;

  // InfluxDB 2.x — precision=ns
  C := TInfluxDBClient.CreateV2('localhost', 8086, 'myorg', 'mybucket', 'mytoken');
  try
    Chk('V2 URL precision=ns',
        C.WriteURL(ipNanoseconds) =
        'http://localhost:8086/api/v2/write?org=myorg&bucket=mybucket&precision=ns');
  finally
    C.Free;
  end;

  // HTTPS scheme
  C := TInfluxDBClient.CreateV1('influx.example.com', 8086, 'prod', '', '', True);
  try
    Chk('HTTPS scheme in URL',
        C.WriteURL(ipSeconds).StartsWith('https://'));
  finally
    C.Free;
  end;
end;

// ── Test 7: Edge cases ────────────────────────────────────────────────────────

procedure TestEdgeCases;
var
  P:   TInfluxPoint;
  Got: Integer;
begin
  Writeln;
  Writeln('--- Test 7: Edge cases ---');

  // No fields → EInfluxError
  Got := 0;
  P := TInfluxPoint.Create('empty');
  try
    try
      P.Build;
    except
      on EInfluxError do Inc(Got);
    end;
  finally
    P.Free;
  end;
  Chk('No fields raises EInfluxError', Got = 1);

  // NowSeconds returns a positive Unix timestamp
  Chk('NowSeconds > 1_700_000_000',
      TInfluxPoint.NowSeconds > 1700000000);

  // Batch AddLine (raw string)
  var Batch := TInfluxBatch.Create;
  try
    Batch.AddLine('raw_measure field=1i');
    Chk('AddLine adds raw line', Batch.Count = 1);
  finally
    Batch.Free;
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== InfluxDB Line Protocol Test ===');
  Writeln;

  TestFieldTypes;
  TestEscaping;
  TestTagsSorted;
  TestTimestamp;
  TestBatch;
  TestURLBuilding;
  TestEdgeCases;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
