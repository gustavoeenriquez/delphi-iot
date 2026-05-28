program MsgPackDemo;

{$APPTYPE CONSOLE}
{$R *.res}

(*
  MsgPack.Types test suite.

  Tests:
    1. Encode  — byte-exact vectors against msgpack spec
    2. Decode  — round-trip decode of known byte sequences
    3. Roundtrip — MPEncode(TMsgPackValue) → MPDecode back
    4. Nested  — arrays-of-maps, maps-of-arrays
*)

uses
  System.SysUtils,
  System.Math,
  System.Generics.Collections,
  MsgPack.Types in 'MsgPack.Types.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Test 1: Encode ────────────────────────────────────────────────────────────

procedure TestEncode;
var
  B:      TBytes;
  LEmpty: TArray<TBytes>;
  LItems: TArray<TBytes>;
  I:      Integer;
begin
  Writeln('--- Test 1: Encode ---');

  // nil
  Chk('nil = c0', BytesToHex(MPEncodeNil) = 'c0');

  // bool
  Chk('false = c2', BytesToHex(MPEncodeBool(False)) = 'c2');
  Chk('true  = c3', BytesToHex(MPEncodeBool(True))  = 'c3');

  // positive fixint
  Chk('uint(0)   = 00', BytesToHex(MPEncodeUInt(0))   = '00');
  Chk('uint(127) = 7f', BytesToHex(MPEncodeUInt(127)) = '7f');

  // uint8
  Chk('uint(128) = cc80', BytesToHex(MPEncodeUInt(128)) = 'cc80');
  Chk('uint(255) = ccff', BytesToHex(MPEncodeUInt(255)) = 'ccff');

  // uint16
  Chk('uint(256)   = cd0100', BytesToHex(MPEncodeUInt(256))   = 'cd0100');
  Chk('uint(65535) = cdffff', BytesToHex(MPEncodeUInt(65535)) = 'cdffff');

  // uint32
  Chk('uint(65536)     = ce00010000', BytesToHex(MPEncodeUInt(65536))     = 'ce00010000');
  Chk('uint(4294967295)= ceffffffff', BytesToHex(MPEncodeUInt(4294967295))= 'ceffffffff');

  // uint64
  Chk('uint(4294967296)= cf0000000100000000',
      BytesToHex(MPEncodeUInt(UInt64(4294967296))) = 'cf0000000100000000');

  // negative fixint
  Chk('int(-1)  = ff', BytesToHex(MPEncodeInt(-1))  = 'ff');
  Chk('int(-32) = e0', BytesToHex(MPEncodeInt(-32)) = 'e0');

  // int8
  Chk('int(-33)  = d0df', BytesToHex(MPEncodeInt(-33))  = 'd0df');
  Chk('int(-128) = d080', BytesToHex(MPEncodeInt(-128)) = 'd080');

  // int16
  Chk('int(-129)   = d1ff7f', BytesToHex(MPEncodeInt(-129))   = 'd1ff7f');
  Chk('int(-32768) = d18000', BytesToHex(MPEncodeInt(-32768)) = 'd18000');

  // int32
  Chk('int(-32769)     = d2ffff7fff', BytesToHex(MPEncodeInt(-32769))     = 'd2ffff7fff');
  Chk('int(-2147483648)= d280000000', BytesToHex(MPEncodeInt(-2147483648))= 'd280000000');

  // int64
  Chk('int(-2147483649) = d3ffffffff7fffffff',
      BytesToHex(MPEncodeInt(Int64(-2147483649))) = 'd3ffffffff7fffffff');

  // positive int via MPEncodeInt
  Chk('MPEncodeInt(0)   = 00', BytesToHex(MPEncodeInt(0))   = '00');
  Chk('MPEncodeInt(127) = 7f', BytesToHex(MPEncodeInt(127)) = '7f');

  // float32 — 1.0 IEEE 754 single: 3f800000
  Chk('float32(1.0) = ca3f800000', BytesToHex(MPEncodeFloat32(1.0)) = 'ca3f800000');

  // float64 — 1.0 IEEE 754 double: 3ff0000000000000
  Chk('float64(1.0) = cb3ff0000000000000',
      BytesToHex(MPEncodeFloat64(1.0)) = 'cb3ff0000000000000');

  // fixstr
  Chk('str("")   = a0', BytesToHex(MPEncodeStr('')) = 'a0');
  Chk('str("hi") = a26869', BytesToHex(MPEncodeStr('hi')) = 'a26869');
  // 31-char string: tag byte = $BF = 'bf'
  Chk('str(31 chars) tag = bf',
      BytesToHex(MPEncodeStr(StringOfChar('x', 31))).Substring(0, 2) = 'bf');

  // str8
  Chk('str(32) tag = d9',
      BytesToHex(MPEncodeStr(StringOfChar('a', 32))).Substring(0, 2) = 'd9');

  // bin8
  B := TBytes.Create($01, $02, $03);
  Chk('bin([01 02 03]) = c403010203', BytesToHex(MPEncodeBin(B)) = 'c403010203');

  // fixarray (empty)
  Chk('array([]) = 90', BytesToHex(MPEncodeArray(LEmpty)) = '90');

  // fixarray [nil, nil]
  Chk('array([nil,nil]) = 92c0c0',
      BytesToHex(MPEncodeArray([MPEncodeNil, MPEncodeNil])) = '92c0c0');

  // array16 (16 elements → tag $DC)
  SetLength(LItems, 16);
  for I := 0 to 15 do LItems[I] := MPEncodeUInt(I);
  B := MPEncodeArray(LItems);
  Chk('array16 tag = dc',      BytesToHex(B).Substring(0, 2) = 'dc');
  Chk('array16 count = 0010',  BytesToHex(B).Substring(2, 4) = '0010');

  // fixmap (empty)
  Chk('map({}) = 80', BytesToHex(MPEncodeMap(LEmpty)) = '80');

  // fixmap {k→7}
  B := MPEncodeMap([MPEncodeStr('k'), MPEncodeUInt(7)]);
  Chk('map({k→7}) tag = 81', BytesToHex(B).Substring(0, 2) = '81');

  // fixext1
  B := TBytes.Create($AA);
  Chk('fixext1 tag = d4',   BytesToHex(MPEncodeExt(5, B)).Substring(0, 2) = 'd4');
  Chk('fixext1 type = 05',  BytesToHex(MPEncodeExt(5, B)).Substring(2, 2) = '05');
  Chk('fixext1 data = aa',  BytesToHex(MPEncodeExt(5, B)).Substring(4, 2) = 'aa');

  // fixext2
  B := TBytes.Create($BB, $CC);
  Chk('fixext2 tag = d5', BytesToHex(MPEncodeExt(1, B)).Substring(0, 2) = 'd5');

  // ext8 (3 bytes data)
  B := TBytes.Create($01, $02, $03);
  Chk('ext8 tag = c7', BytesToHex(MPEncodeExt(2, B)).Substring(0, 2) = 'c7');
  Chk('ext8 len = 03', BytesToHex(MPEncodeExt(2, B)).Substring(2, 2) = '03');
end;

// ── Test 2: Decode ────────────────────────────────────────────────────────────

procedure TestDecode;
var B: TBytes; V: TMsgPackValue; O: Integer;
begin
  Writeln;
  Writeln('--- Test 2: Decode ---');

  // nil
  B := TBytes.Create($C0); O := 0;
  V := MPDecode(B, O);
  try
    Chk('Decode nil', V.Kind = mkNull);
    Chk('Decode nil: offset = 1', O = 1);
  finally V.Free; end;

  // false
  B := TBytes.Create($C2); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode false', (V.Kind = mkBool) and not V.BoolVal);
  finally V.Free; end;

  // true
  B := TBytes.Create($C3); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode true', (V.Kind = mkBool) and V.BoolVal);
  finally V.Free; end;

  // positive fixint 42
  B := TBytes.Create(42); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode fixint 42', (V.Kind = mkUInt) and (V.UIntVal = 42));
  finally V.Free; end;

  // negative fixint -1 = $FF
  B := TBytes.Create($FF); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode fixint -1', (V.Kind = mkInt) and (V.IntVal = -1));
  finally V.Free; end;

  // negative fixint -32 = $E0
  B := TBytes.Create($E0); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode fixint -32', (V.Kind = mkInt) and (V.IntVal = -32));
  finally V.Free; end;

  // uint8
  B := TBytes.Create($CC, $80); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode uint8 128', (V.Kind = mkUInt) and (V.UIntVal = 128));
  finally V.Free; end;

  // uint16
  B := TBytes.Create($CD, $01, $00); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode uint16 256', (V.Kind = mkUInt) and (V.UIntVal = 256));
  finally V.Free; end;

  // uint32
  B := TBytes.Create($CE, $00, $01, $00, $00); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode uint32 65536', (V.Kind = mkUInt) and (V.UIntVal = 65536));
  finally V.Free; end;

  // int8 -33 = $D0 $DF
  B := TBytes.Create($D0, $DF); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode int8 -33', (V.Kind = mkInt) and (V.IntVal = -33));
  finally V.Free; end;

  // int16 -129
  B := TBytes.Create($D1, $FF, $7F); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode int16 -129', (V.Kind = mkInt) and (V.IntVal = -129));
  finally V.Free; end;

  // int32 -32769
  B := TBytes.Create($D2, $FF, $FF, $7F, $FF); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode int32 -32769', (V.Kind = mkInt) and (V.IntVal = -32769));
  finally V.Free; end;

  // float32 1.0
  B := TBytes.Create($CA, $3F, $80, $00, $00); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode float32 1.0', (V.Kind = mkFloat32) and (Abs(V.F32Val - 1.0) < 1e-6));
  finally V.Free; end;

  // float64 1.0
  B := TBytes.Create($CB, $3F, $F0, $00, $00, $00, $00, $00, $00); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode float64 1.0', (V.Kind = mkFloat64) and (Abs(V.F64Val - 1.0) < 1e-15));
  finally V.Free; end;

  // fixstr "hi"
  B := TBytes.Create($A2, $68, $69); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode fixstr "hi"', (V.Kind = mkStr) and (V.StrVal = 'hi'));
  finally V.Free; end;

  // bin8 [01 02]
  B := TBytes.Create($C4, $02, $01, $02); O := 0;
  V := MPDecode(B, O);
  try Chk('Decode bin8 [01 02]', (V.Kind = mkBin) and (Length(V.BinVal) = 2) and
                                 (V.BinVal[0] = $01) and (V.BinVal[1] = $02));
  finally V.Free; end;

  // fixarray [1, 2, 3]
  B := TBytes.Create($93, $01, $02, $03); O := 0;
  V := MPDecode(B, O);
  try
    Chk('Decode fixarray count = 3',  (V.Kind = mkArray) and (V.Items.Count = 3));
    Chk('Decode fixarray [0] = 1',    V.Items[0].UIntVal = 1);
    Chk('Decode fixarray [2] = 3',    V.Items[2].UIntVal = 3);
  finally V.Free; end;

  // fixmap {"a": 1}  → 81 a1 61 01
  B := TBytes.Create($81, $A1, $61, $01); O := 0;
  V := MPDecode(B, O);
  try
    Chk('Decode fixmap count = 1',    (V.Kind = mkMap) and (V.Keys.Count = 1));
    Chk('Decode fixmap key = "a"',    V.Keys[0].StrVal = 'a');
    Chk('Decode fixmap val = 1',      V.Values[0].UIntVal = 1);
  finally V.Free; end;

  // fixext1
  B := TBytes.Create($D4, $05, $AA); O := 0;
  V := MPDecode(B, O);
  try
    Chk('Decode fixext1 type = 5',    (V.Kind = mkExt) and (V.ExtType = 5));
    Chk('Decode fixext1 data = aa',   (Length(V.ExtData) = 1) and (V.ExtData[0] = $AA));
  finally V.Free; end;
end;

// ── Test 3: Roundtrip via TMsgPackValue ───────────────────────────────────────

procedure TestRoundtrip;
var
  V, W: TMsgPackValue;
  VI, VK: TMsgPackValue;
  B: TBytes;
  O: Integer;
begin
  Writeln;
  Writeln('--- Test 3: Roundtrip ---');

  // nil
  V := TMsgPackValue.Create; V.Kind := mkNull;
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT nil', W.Kind = mkNull); finally W.Free; end;

  // bool true
  V := TMsgPackValue.Create; V.Kind := mkBool; V.BoolVal := True;
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT bool true', (W.Kind = mkBool) and W.BoolVal); finally W.Free; end;

  // uint 1000
  V := TMsgPackValue.Create; V.Kind := mkUInt; V.UIntVal := 1000;
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT uint 1000', (W.Kind = mkUInt) and (W.UIntVal = 1000)); finally W.Free; end;

  // int -500
  V := TMsgPackValue.Create; V.Kind := mkInt; V.IntVal := -500;
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT int -500', (W.Kind = mkInt) and (W.IntVal = -500)); finally W.Free; end;

  // float64
  V := TMsgPackValue.Create; V.Kind := mkFloat64; V.F64Val := 3.14159;
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT float64 pi', (W.Kind = mkFloat64) and (Abs(W.F64Val - 3.14159) < 1e-12));
  finally W.Free; end;

  // str
  V := TMsgPackValue.Create; V.Kind := mkStr; V.StrVal := 'hello';
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT str "hello"', (W.Kind = mkStr) and (W.StrVal = 'hello'));
  finally W.Free; end;

  // bin
  V := TMsgPackValue.Create; V.Kind := mkBin;
  V.BinVal := TBytes.Create($DE, $AD, $BE, $EF);
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT bin [de ad be ef]', (W.Kind = mkBin) and (Length(W.BinVal) = 4) and
                                   (W.BinVal[3] = $EF));
  finally W.Free; end;

  // ext
  V := TMsgPackValue.Create;
  V.Kind := mkExt; V.ExtType := 42;
  V.ExtData := TBytes.Create($01, $02);
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try Chk('RT ext type=42 len=2', (W.Kind = mkExt) and (W.ExtType = 42) and
                                   (Length(W.ExtData) = 2) and (W.ExtData[0] = $01));
  finally W.Free; end;

  // array [10, 20, 30]
  V := TMsgPackValue.Create; V.Kind := mkArray;
  V.Items := TObjectList<TMsgPackValue>.Create(True);
  VI := TMsgPackValue.Create; VI.Kind := mkUInt; VI.UIntVal := 10; V.Items.Add(VI);
  VI := TMsgPackValue.Create; VI.Kind := mkUInt; VI.UIntVal := 20; V.Items.Add(VI);
  VI := TMsgPackValue.Create; VI.Kind := mkUInt; VI.UIntVal := 30; V.Items.Add(VI);
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try
    Chk('RT array count = 3',  (W.Kind = mkArray) and (W.Items.Count = 3));
    Chk('RT array [0] = 10',   W.Items[0].UIntVal = 10);
    Chk('RT array [2] = 30',   W.Items[2].UIntVal = 30);
  finally W.Free; end;

  // map {"id": 99}
  V := TMsgPackValue.Create; V.Kind := mkMap;
  V.Keys   := TObjectList<TMsgPackValue>.Create(True);
  V.Values := TObjectList<TMsgPackValue>.Create(True);
  VK := TMsgPackValue.Create; VK.Kind := mkStr; VK.StrVal := 'id'; V.Keys.Add(VK);
  VI := TMsgPackValue.Create; VI.Kind := mkUInt; VI.UIntVal := 99; V.Values.Add(VI);
  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try
    Chk('RT map count = 1',       (W.Kind = mkMap) and (W.Keys.Count = 1));
    Chk('RT map key = "id"',      W.Keys[0].StrVal = 'id');
    Chk('RT map val = 99',        W.Values[0].UIntVal = 99);
  finally W.Free; end;
end;

// ── Test 4: Nested ────────────────────────────────────────────────────────────

procedure TestNested;
var
  V, W:  TMsgPackValue;
  M, A:  TMsgPackValue;
  K, Vl: TMsgPackValue;
  MI, AI, KI, KO: TMsgPackValue;
  VI2: TMsgPackValue;
  B:   TBytes;
  O:   Integer;
  Idx: Integer;
  S:   string;
  Base: Integer;
begin
  Writeln;
  Writeln('--- Test 4: Nested ---');

  // array of maps: [{id:1, val:"a"}, {id:2, val:"b"}]
  V := TMsgPackValue.Create; V.Kind := mkArray;
  V.Items := TObjectList<TMsgPackValue>.Create(True);

  for Idx := 1 to 2 do
  begin
    M := TMsgPackValue.Create; M.Kind := mkMap;
    M.Keys   := TObjectList<TMsgPackValue>.Create(True);
    M.Values := TObjectList<TMsgPackValue>.Create(True);

    K := TMsgPackValue.Create; K.Kind := mkStr; K.StrVal := 'id'; M.Keys.Add(K);
    Vl := TMsgPackValue.Create; Vl.Kind := mkUInt; Vl.UIntVal := Idx; M.Values.Add(Vl);

    K := TMsgPackValue.Create; K.Kind := mkStr; K.StrVal := 'val'; M.Keys.Add(K);
    Vl := TMsgPackValue.Create; Vl.Kind := mkStr;
    if Idx = 1 then Vl.StrVal := 'a' else Vl.StrVal := 'b';
    M.Values.Add(Vl);

    V.Items.Add(M);
  end;

  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try
    Chk('Nested arr count = 2',     (W.Kind = mkArray) and (W.Items.Count = 2));
    Chk('Nested [0] is map',        W.Items[0].Kind = mkMap);
    Chk('Nested [0].id = 1',        W.Items[0].Values[0].UIntVal = 1);
    Chk('Nested [0].val = "a"',     W.Items[0].Values[1].StrVal = 'a');
    Chk('Nested [1].id = 2',        W.Items[1].Values[0].UIntVal = 2);
    Chk('Nested [1].val = "b"',     W.Items[1].Values[1].StrVal = 'b');
  finally W.Free; end;

  // map of arrays: {xs: [10,20], ys: [30,40]}
  V := TMsgPackValue.Create; V.Kind := mkMap;
  V.Keys   := TObjectList<TMsgPackValue>.Create(True);
  V.Values := TObjectList<TMsgPackValue>.Create(True);

  for S in TArray<string>.Create('xs', 'ys') do
  begin
    K := TMsgPackValue.Create; K.Kind := mkStr; K.StrVal := S; V.Keys.Add(K);
    A := TMsgPackValue.Create; A.Kind := mkArray;
    A.Items := TObjectList<TMsgPackValue>.Create(True);
    if S = 'xs' then Base := 10 else Base := 30;
    Vl := TMsgPackValue.Create; Vl.Kind := mkUInt; Vl.UIntVal := Base;      A.Items.Add(Vl);
    Vl := TMsgPackValue.Create; Vl.Kind := mkUInt; Vl.UIntVal := Base + 10; A.Items.Add(Vl);
    V.Values.Add(A);
  end;

  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try
    Chk('Map-of-arr count = 2',     (W.Kind = mkMap) and (W.Keys.Count = 2));
    Chk('Map-of-arr xs[0] = 10',    W.Values[0].Items[0].UIntVal = 10);
    Chk('Map-of-arr xs[1] = 20',    W.Values[0].Items[1].UIntVal = 20);
    Chk('Map-of-arr ys[0] = 30',    W.Values[1].Items[0].UIntVal = 30);
    Chk('Map-of-arr ys[1] = 40',    W.Values[1].Items[1].UIntVal = 40);
  finally W.Free; end;

  // deep nesting: {outer: {inner: [1,2,3]}}
  V := TMsgPackValue.Create; V.Kind := mkMap;
  V.Keys   := TObjectList<TMsgPackValue>.Create(True);
  V.Values := TObjectList<TMsgPackValue>.Create(True);
  KO := TMsgPackValue.Create; KO.Kind := mkStr; KO.StrVal := 'outer'; V.Keys.Add(KO);

  MI := TMsgPackValue.Create; MI.Kind := mkMap;
  MI.Keys   := TObjectList<TMsgPackValue>.Create(True);
  MI.Values := TObjectList<TMsgPackValue>.Create(True);
  KI := TMsgPackValue.Create; KI.Kind := mkStr; KI.StrVal := 'inner'; MI.Keys.Add(KI);

  AI := TMsgPackValue.Create; AI.Kind := mkArray;
  AI.Items := TObjectList<TMsgPackValue>.Create(True);
  for Idx := 1 to 3 do
  begin
    VI2 := TMsgPackValue.Create; VI2.Kind := mkUInt; VI2.UIntVal := Idx;
    AI.Items.Add(VI2);
  end;
  MI.Values.Add(AI);
  V.Values.Add(MI);

  B := MPEncode(V); V.Free;
  O := 0; W := MPDecode(B, O);
  try
    Chk('Deep nest: outer is map',        W.Kind = mkMap);
    Chk('Deep nest: outer.outer is map',  W.Values[0].Kind = mkMap);
    Chk('Deep nest: inner is array',      W.Values[0].Values[0].Kind = mkArray);
    Chk('Deep nest: inner[0] = 1',        W.Values[0].Values[0].Items[0].UIntVal = 1);
    Chk('Deep nest: inner[2] = 3',        W.Values[0].Values[0].Items[2].UIntVal = 3);
  finally W.Free; end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== MessagePack Test ===');
  Writeln;

  TestEncode;
  TestDecode;
  TestRoundtrip;
  TestNested;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
