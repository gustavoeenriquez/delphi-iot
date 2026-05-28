program JSONHelperDemo;

{$APPTYPE CONSOLE}
{$R *.res}

(*
  JSON.Helper test suite.

  Tests:
    1. TJSONNav   — navigation / extraction from a parsed tree
    2. TJSONDoc   — owned document: parse, navigate, re-serialize
    3. TJSONBuilder — fluent object/array builder
    4. Roundtrip  — build → parse → extract; parse → re-serialize
*)

uses
  System.SysUtils,
  System.Math,
  JSON.Helper in 'JSON.Helper.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Test 1: TJSONNav ──────────────────────────────────────────────────────────

procedure TestNav;
const
  JSRC = '{"name":"esp32","temp":23.5,"count":42,"active":true,' +
         '"flag":false,"data":null,' +
         '"readings":[10,20,30],' +
         '"sensor":{"id":"A","value":100}}';
var
  D:    TJSONDoc;
  R, S: TJSONNav;
  LKeys: TArray<string>;
begin
  Writeln('--- Test 1: TJSONNav ---');

  D := TJSONDoc.Create(JSRC);
  try
    R := D.Root;

    Chk('Root.IsValid',       R.IsValid);
    Chk('Root.IsObject',      R.IsObject);
    Chk('Root.IsArray = False', not R.IsArray);

    // String
    Chk('"name" AsString',    R.Get('name').AsString = 'esp32');

    // Float
    Chk('"temp" AsFloat',     R.Get('temp').AsFloat = 23.5);

    // Integer
    Chk('"count" AsInt',      R.Get('count').AsInt = 42);
    Chk('"count" AsInt64',    R.Get('count').AsInt64 = 42);

    // Bool
    Chk('"active" AsBool = True',  R.Get('active').AsBool = True);
    Chk('"flag"   AsBool = False', R.Get('flag').AsBool   = False);

    // Null
    Chk('"data" IsNull',     R.Get('data').IsNull);
    Chk('"data" IsValid',    R.Get('data').IsValid);  // node exists, value is null

    // Missing
    Chk('Missing IsValid = False',        not R.Get('xyz').IsValid);
    Chk('Missing AsString = default',     R.Get('xyz').AsString('DEF') = 'DEF');
    Chk('Missing AsFloat  = default',     R.Get('xyz').AsFloat(-1)     = -1);

    // Array traversal
    S := R.Get('readings');
    Chk('"readings" IsArray',             S.IsArray);
    Chk('"readings" Count = 3',           S.Count = 3);
    Chk('"readings"[0] = 10',            S.Get(0).AsInt = 10);
    Chk('"readings"[2] = 30',            S.Get(2).AsInt = 30);
    Chk('"readings"[5] IsValid = False',  not S.Get(5).IsValid);

    // Nested object
    S := R.Get('sensor');
    Chk('"sensor" IsObject',              S.IsObject);
    Chk('"sensor"."id" = "A"',           S.Get('id').AsString = 'A');
    Chk('"sensor"."value" = 100',        S.Get('value').AsInt = 100);

    // Keys
    LKeys := S.Keys;
    Chk('"sensor" Keys count = 2',       Length(LKeys) = 2);

    // ToJSON
    Chk('"name" node ToJSON = "esp32"',  R.Get('name').ToJSON = '"esp32"');
    Chk('Null node ToJSON = null',       R.Get('data').ToJSON = 'null');

  finally
    D.Free;
  end;
end;

// ── Test 2: TJSONDoc ──────────────────────────────────────────────────────────

procedure TestDoc;
var D: TJSONDoc; S: string;
begin
  Writeln;
  Writeln('--- Test 2: TJSONDoc ---');

  // Simple object parse
  D := TJSONDoc.Create('{"x":7}');
  try
    Chk('Parse object: Root.IsValid',   D.Root.IsValid);
    Chk('Parse object: x = 7',         D.Root.Get('x').AsInt = 7);
    S := D.ToJSON;
    Chk('ToJSON round: contains "x"',   S.Contains('"x"'));
    Chk('ToJSON round: contains 7',     S.Contains('7'));
  finally
    D.Free;
  end;

  // Array at root
  D := TJSONDoc.Create('[1,2,3]');
  try
    Chk('Array root: IsArray',     D.Root.IsArray);
    Chk('Array root: Count = 3',   D.Root.Count = 3);
    Chk('Array root: [1] = 2',     D.Root.Get(1).AsInt = 2);
  finally
    D.Free;
  end;

  // Invalid JSON
  D := TJSONDoc.Create('{{not valid json');
  try
    Chk('Invalid JSON: Root.IsValid = False', not D.Root.IsValid);
    Chk('Invalid JSON: ToJSON = empty',       D.ToJSON = '');
  finally
    D.Free;
  end;
end;

// ── Test 3: TJSONBuilder ──────────────────────────────────────────────────────

procedure TestBuilder;
var B: TJSONBuilder; S: string;
begin
  Writeln;
  Writeln('--- Test 3: TJSONBuilder ---');

  // Empty object
  B := TJSONBuilder.Create;
  try
    B.BeginObj.EndObj;
    Chk('Empty object = {}', B.Build = '{}');
  finally B.Free; end;

  // Empty array
  B := TJSONBuilder.Create;
  try
    B.BeginArr.EndArr;
    Chk('Empty array  = []', B.Build = '[]');
  finally B.Free; end;

  // String pair
  B := TJSONBuilder.Create;
  try
    B.BeginObj.Key('msg').Str('hello').EndObj;
    Chk('String pair', B.Build = '{"msg":"hello"}');
  finally B.Free; end;

  // Integer number
  B := TJSONBuilder.Create;
  try
    B.BeginObj.Key('n').Num(Int64(42)).EndObj;
    Chk('Int64 number', B.Build = '{"n":42}');
  finally B.Free; end;

  // Bool values
  B := TJSONBuilder.Create;
  try
    B.BeginObj.Key('a').Bool_(True).Key('b').Bool_(False).EndObj;
    S := B.Build;
    Chk('Bool true',  S.Contains('"a":true'));
    Chk('Bool false', S.Contains('"b":false'));
  finally B.Free; end;

  // Null value
  B := TJSONBuilder.Create;
  try
    B.BeginObj.Key('v').Null_.EndObj;
    Chk('Null value', B.Build = '{"v":null}');
  finally B.Free; end;

  // Multiple pairs
  B := TJSONBuilder.Create;
  try
    B.BeginObj
      .Key('id').Str('esp32')
      .Key('fw').Num(Int64(2))
     .EndObj;
    S := B.Build;
    Chk('Multi pairs: id',  S.Contains('"id":"esp32"'));
    Chk('Multi pairs: fw',  S.Contains('"fw":2'));
  finally B.Free; end;

  // Nested object
  B := TJSONBuilder.Create;
  try
    B.BeginObj
      .Key('device').Str('esp32')
      .Key('loc')
        .BeginObj
          .Key('lat').Num(1.23)
          .Key('lng').Num(4.56)
        .EndObj
     .EndObj;
    S := B.Build;
    Chk('Nested obj: outer key',    S.Contains('"device"'));
    Chk('Nested obj: inner key',    S.Contains('"loc"'));
    Chk('Nested obj: inner value',  S.Contains('"lat"'));
  finally B.Free; end;

  // Array of integers
  B := TJSONBuilder.Create;
  try
    B.BeginArr
      .Num(Int64(1)).Num(Int64(2)).Num(Int64(3))
     .EndArr;
    Chk('Int array', B.Build = '[1,2,3]');
  finally B.Free; end;

  // Array of strings
  B := TJSONBuilder.Create;
  try
    B.BeginArr.Str('a').Str('b').EndArr;
    Chk('String array', B.Build = '["a","b"]');
  finally B.Free; end;

  // Object with array value
  B := TJSONBuilder.Create;
  try
    B.BeginObj
      .Key('vals')
      .BeginArr.Num(Int64(10)).Num(Int64(20)).EndArr
     .EndObj;
    S := B.Build;
    Chk('Obj with array: key',   S.Contains('"vals"'));
    Chk('Obj with array: items', S.Contains('[10,20]'));
  finally B.Free; end;

  // Build is idempotent
  B := TJSONBuilder.Create;
  try
    B.BeginObj.Key('x').Num(Int64(1)).EndObj;
    Chk('Build idempotent', B.Build = B.Build);
  finally B.Free; end;
end;

// ── Test 4: Roundtrip ─────────────────────────────────────────────────────────

procedure TestRoundtrip;
var
  B: TJSONBuilder;
  D: TJSONDoc;
  S: string;
begin
  Writeln;
  Writeln('--- Test 4: Roundtrip ---');

  // Build → parse → navigate
  B := TJSONBuilder.Create;
  try
    B.BeginObj
      .Key('device').Str('esp32')
      .Key('temp').Num(23.5)
      .Key('ok').Bool_(True)
     .EndObj;
    S := B.Build;
  finally B.Free; end;

  D := TJSONDoc.Create(S);
  try
    Chk('RT: device = esp32',  D.Root.Get('device').AsString = 'esp32');
    Chk('RT: temp ≈ 23.5',     Abs(D.Root.Get('temp').AsFloat - 23.5) < 1e-9);
    Chk('RT: ok = True',       D.Root.Get('ok').AsBool = True);
  finally D.Free; end;

  // Nested array roundtrip
  B := TJSONBuilder.Create;
  try
    B.BeginObj
      .Key('data')
      .BeginArr.Num(Int64(1)).Num(Int64(2)).Num(Int64(3)).EndArr
     .EndObj;
    S := B.Build;
  finally B.Free; end;

  D := TJSONDoc.Create(S);
  try
    Chk('RT array: Count = 3',      D.Root.Get('data').Count = 3);
    Chk('RT array: [0] = 1',        D.Root.Get('data').Get(0).AsInt = 1);
    Chk('RT array: [2] = 3',        D.Root.Get('data').Get(2).AsInt = 3);
  finally D.Free; end;

  // Parse complex JSON and navigate
  D := TJSONDoc.Create(
    '{"mqtt":{"broker":"127.0.0.1","port":1883,"tls":false},"qos":2}');
  try
    Chk('Complex: broker host',  D.Root.Get('mqtt').Get('broker').AsString = '127.0.0.1');
    Chk('Complex: port',         D.Root.Get('mqtt').Get('port').AsInt = 1883);
    Chk('Complex: tls = False',  D.Root.Get('mqtt').Get('tls').AsBool = False);
    Chk('Complex: qos = 2',      D.Root.Get('qos').AsInt = 2);
  finally D.Free; end;

  // ToJSON → re-parse → same value
  D := TJSONDoc.Create('{"n":99}');
  try
    S := D.ToJSON;
  finally D.Free; end;

  D := TJSONDoc.Create(S);
  try
    Chk('ToJSON re-parse: n = 99', D.Root.Get('n').AsInt = 99);
  finally D.Free; end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== JSON Helper Test ===');
  Writeln;

  TestNav;
  TestDoc;
  TestBuilder;
  TestRoundtrip;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
