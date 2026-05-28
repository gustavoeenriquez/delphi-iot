program CBORDemo;

{$APPTYPE CONSOLE}
{$R *.res}

(*
  CBOR (RFC 7049 / RFC 8949) codec test suite.

  Tests:
    1. Encode (byte-exact against RFC 7049 Appendix A test vectors)
    2. Decode (verify decoded TCBORValue fields)
    3. Roundtrip encode(decode(encode(x))) = encode(x)
    4. CBOREncode / CBORDecode with TCBORValue tree
    5. Nested structures and tag handling
*)

uses
  System.SysUtils,
  System.Classes,
  System.Generics.Collections,
  CBOR.Types in 'CBOR.Types.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Test 1: Encode — byte-exact RFC 7049 Appendix A vectors ──────────────────

procedure TestEncode;
begin
  Writeln('--- Test 1: Encode ---');

  // Simple values
  Chk('Null    = f6',    BytesToHex(CBOREncodeNull)         = 'f6');
  Chk('Undef   = f7',    BytesToHex(CBOREncodeUndefined)    = 'f7');
  Chk('False   = f4',    BytesToHex(CBOREncodeBool(False))  = 'f4');
  Chk('True    = f5',    BytesToHex(CBOREncodeBool(True))   = 'f5');

  // Unsigned integers
  Chk('UInt 0  = 00',    BytesToHex(CBOREncodeUInt(0))      = '00');
  Chk('UInt 1  = 01',    BytesToHex(CBOREncodeUInt(1))      = '01');
  Chk('UInt 23 = 17',    BytesToHex(CBOREncodeUInt(23))     = '17');
  Chk('UInt 24 = 1818',  BytesToHex(CBOREncodeUInt(24))     = '1818');
  Chk('UInt 255= 18ff',  BytesToHex(CBOREncodeUInt(255))    = '18ff');
  Chk('UInt 256= 190100',BytesToHex(CBOREncodeUInt(256))    = '190100');
  Chk('UInt 1000= 1903e8',BytesToHex(CBOREncodeUInt(1000))  = '1903e8');
  Chk('UInt 1000000000000 = 1b000000e8d4a51000',
      BytesToHex(CBOREncodeUInt(1000000000000))            = '1b000000e8d4a51000');

  // Negative integers
  Chk('NInt -1  = 20',   BytesToHex(CBOREncodeNInt(-1))     = '20');
  Chk('NInt -10 = 29',   BytesToHex(CBOREncodeNInt(-10))    = '29');
  Chk('NInt -100= 3863', BytesToHex(CBOREncodeNInt(-100))   = '3863');
  Chk('NInt -1000= 3903e7',BytesToHex(CBOREncodeNInt(-1000))= '3903e7');

  // Byte strings
  Chk('Bytes []      = 40',       BytesToHex(CBOREncodeBytes(nil))              = '40');
  Chk('Bytes [1,2,3,4]= 4401020304',
      BytesToHex(CBOREncodeBytes(TBytes.Create(1,2,3,4)))   = '4401020304');

  // Text strings
  Chk('Text ""   = 60',           BytesToHex(CBOREncodeText(''))                = '60');
  Chk('Text "a"  = 6161',         BytesToHex(CBOREncodeText('a'))               = '6161');
  Chk('Text "IETF"= 6449455446',  BytesToHex(CBOREncodeText('IETF'))            = '6449455446');

  // Arrays
  Chk('Array [] = 80',            BytesToHex(CBOREncodeArray([]))               = '80');
  Chk('Array [1,2,3] = 83010203',
      BytesToHex(CBOREncodeArray([CBOREncodeUInt(1),
                                   CBOREncodeUInt(2),
                                   CBOREncodeUInt(3)]))                          = '83010203');

  // Maps
  Chk('Map {} = a0',              BytesToHex(CBOREncodeMap([]))                 = 'a0');
  Chk('Map {1:2} = a10102',
      BytesToHex(CBOREncodeMap([CBOREncodeUInt(1),
                                 CBOREncodeUInt(2)]))                            = 'a10102');

  // Floats
  Chk('Float32 100000.0 = fa47c35000',
      BytesToHex(CBOREncodeFloat32(100000.0))                                    = 'fa47c35000');
  Chk('Float64 1.1 = fb3ff199999999999a',
      BytesToHex(CBOREncodeFloat64(1.1))                                         = 'fb3ff199999999999a');

  // Tag
  Chk('Tag 1 over 0 = c100',
      BytesToHex(CBOREncodeTag(1, CBOREncodeUInt(0)))                            = 'c100');
end;

// ── Test 2: Decode ────────────────────────────────────────────────────────────

procedure TestDecode;
var
  V:      TCBORValue;
  Off:    Integer;
  LBytes: TBytes;
begin
  Writeln;
  Writeln('--- Test 2: Decode ---');

  // Null
  LBytes := TBytes.Create($F6); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode null: Kind = ckNull',   V.Kind = ckNull);  V.Free;

  // Bool false
  LBytes := TBytes.Create($F4); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode false: BoolVal = False', (V.Kind = ckBool) and not V.BoolVal);  V.Free;

  // Bool true
  LBytes := TBytes.Create($F5); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode true: BoolVal = True', (V.Kind = ckBool) and V.BoolVal);  V.Free;

  // UInt 0
  LBytes := TBytes.Create($00); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode UInt 0',  (V.Kind = ckUInt) and (V.UIntVal = 0));  V.Free;

  // UInt 23
  LBytes := TBytes.Create($17); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode UInt 23', (V.Kind = ckUInt) and (V.UIntVal = 23)); V.Free;

  // UInt 1000 (2-byte arg)
  LBytes := TBytes.Create($19, $03, $E8); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode UInt 1000', (V.Kind = ckUInt) and (V.UIntVal = 1000)); V.Free;

  // NInt -1
  LBytes := TBytes.Create($20); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode NInt -1: AsInt64 = -1', (V.Kind = ckNInt) and (V.AsInt64 = -1)); V.Free;

  // NInt -100
  LBytes := TBytes.Create($38, $63); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode NInt -100: AsInt64 = -100', (V.Kind = ckNInt) and (V.AsInt64 = -100)); V.Free;

  // Bytes
  LBytes := TBytes.Create($44, $01, $02, $03, $04); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode bytes [1,2,3,4]: length = 4',
      (V.Kind = ckBytes) and (Length(V.BytesVal) = 4) and
      (V.BytesVal[0] = 1) and (V.BytesVal[3] = 4));
  V.Free;

  // Text "IETF"
  LBytes := TBytes.Create($64, $49, $45, $54, $46); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode text "IETF"', (V.Kind = ckText) and (V.TextVal = 'IETF')); V.Free;

  // Array [1, 2, 3]
  LBytes := TBytes.Create($83, $01, $02, $03); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode array [1,2,3]: length = 3',  (V.Kind = ckArray) and (V.ItemCount = 3));
  Chk('Decode array [1,2,3]: item[0] = 1', (V.ArrayItems[0].UIntVal = 1));
  Chk('Decode array [1,2,3]: item[2] = 3', (V.ArrayItems[2].UIntVal = 3));
  V.Free;

  // Map {1: 2}
  LBytes := TBytes.Create($A1, $01, $02); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode map {1:2}: ItemCount = 1', (V.Kind = ckMap) and (V.ItemCount = 1));
  Chk('Decode map {1:2}: key = 1',   (V.MapKeys[0].UIntVal = 1));
  Chk('Decode map {1:2}: value = 2', (V.MapValues[0].UIntVal = 2));
  V.Free;

  // Float32 (100000.0 = FA 47 C3 50 00)
  LBytes := TBytes.Create($FA, $47, $C3, $50, $00); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode float32 100000.0', (V.Kind = ckFloat) and (Abs(V.FloatVal - 100000.0) < 1e-3));
  V.Free;

  // Float16 1.5 = F9 3E 00
  LBytes := TBytes.Create($F9, $3E, $00); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode float16 1.5', (V.Kind = ckFloat) and (Abs(V.FloatVal - 1.5) < 1e-10));
  V.Free;

  // Tag 1 (epoch datetime) over UInt 0
  LBytes := TBytes.Create($C1, $00); Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Decode tag 1 over 0: Kind = ckTag',         V.Kind = ckTag);
  Chk('Decode tag 1 over 0: TagNum = 1',           V.TagNum = 1);
  Chk('Decode tag 1 over 0: content = UInt 0',
      (V.TagContent.Kind = ckUInt) and (V.TagContent.UIntVal = 0));
  V.Free;
end;

// ── Test 3: Roundtrip via TCBORValue ─────────────────────────────────────────

procedure TestRoundtrip;
var
  V, V2: TCBORValue;
  Off:   Integer;
  LEnc1, LEnc2: TBytes;

  procedure RT(const ALabel: string);
  begin
    LEnc1 := CBOREncode(V);
    Off   := 0;
    V2    := CBORDecode(LEnc1, Off);
    LEnc2 := CBOREncode(V2);
    Chk(ALabel + ': encode(decode(encode)) = encode',
        BytesToHex(LEnc1) = BytesToHex(LEnc2));
    V2.Free;
    V.Free;
  end;

begin
  Writeln;
  Writeln('--- Test 3: Roundtrip ---');

  // Null
  V := TCBORValue.Create; V.Kind := ckNull;
  RT('Null');

  // Bool
  V := TCBORValue.Create; V.Kind := ckBool; V.BoolVal := True;
  RT('Bool true');

  // UInt large
  V := TCBORValue.Create; V.Kind := ckUInt; V.UIntVal := 1000000000000;
  RT('UInt 1000000000000');

  // NInt
  V := TCBORValue.Create; V.Kind := ckNInt; V.NIntVal := UInt64(-1 - (-1000));
  RT('NInt -1000');

  // Bytes
  V := TCBORValue.Create; V.Kind := ckBytes; V.BytesVal := TBytes.Create($DE,$AD,$BE,$EF);
  RT('Bytes [DE AD BE EF]');

  // Text
  V := TCBORValue.Create; V.Kind := ckText; V.TextVal := 'hello CBOR';
  RT('Text "hello CBOR"');

  // Float64
  V := TCBORValue.Create; V.Kind := ckFloat; V.FloatVal := 3.14159265358979;
  RT('Float64 pi');

  // Array [1, "two", null]
  V := TCBORValue.Create;
  V.Kind       := ckArray;
  V.ArrayItems := TList<TCBORValue>.Create;
  var VI1 := TCBORValue.Create; VI1.Kind := ckUInt; VI1.UIntVal := 1;
  var VI2 := TCBORValue.Create; VI2.Kind := ckText; VI2.TextVal := 'two';
  var VI3 := TCBORValue.Create; VI3.Kind := ckNull;
  V.ArrayItems.Add(VI1); V.ArrayItems.Add(VI2); V.ArrayItems.Add(VI3);
  RT('Array [1, "two", null]');

  // Map {"a": 1, "b": false}
  V := TCBORValue.Create;
  V.Kind      := ckMap;
  V.MapKeys   := TList<TCBORValue>.Create;
  V.MapValues := TList<TCBORValue>.Create;
  var MK1 := TCBORValue.Create; MK1.Kind := ckText; MK1.TextVal := 'a';
  var MV1 := TCBORValue.Create; MV1.Kind := ckUInt; MV1.UIntVal := 1;
  var MK2 := TCBORValue.Create; MK2.Kind := ckText; MK2.TextVal := 'b';
  var MV2 := TCBORValue.Create; MV2.Kind := ckBool; MV2.BoolVal := False;
  V.MapKeys.Add(MK1); V.MapValues.Add(MV1);
  V.MapKeys.Add(MK2); V.MapValues.Add(MV2);
  RT('Map {"a":1, "b":false}');

  // Tag 42 over text "uuid"
  V := TCBORValue.Create;
  V.Kind    := ckTag;
  V.TagNum  := 42;
  var TC := TCBORValue.Create; TC.Kind := ckText; TC.TextVal := 'uuid';
  V.TagContent := TC;
  RT('Tag 42 over "uuid"');
end;

// ── Test 4: Nested decode ─────────────────────────────────────────────────────

procedure TestNested;
var
  V:   TCBORValue;
  Off: Integer;
  LBytes: TBytes;
begin
  Writeln;
  Writeln('--- Test 4: Nested ---');

  // [[1,2],[3,4]] = 82 82 01 02 82 03 04
  LBytes := TBytes.Create($82, $82, $01, $02, $82, $03, $04);
  Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Nested array: outer length = 2', (V.Kind = ckArray) and (V.ItemCount = 2));
  Chk('Nested array: inner[0] length = 2', V.ArrayItems[0].ItemCount = 2);
  Chk('Nested array: inner[0][1] = 2',
      V.ArrayItems[0].ArrayItems[1].UIntVal = 2);
  Chk('Nested array: inner[1][0] = 3',
      V.ArrayItems[1].ArrayItems[0].UIntVal = 3);
  V.Free;

  // Map {"temp": 23} — keys as text, values as uint
  // a1 6474656d70 17
  // a1 = map(1), 64 = text(4), 74656d70 = "temp", 17 = uint(23)
  LBytes := TBytes.Create($A1, $64, $74, $65, $6D, $70, $17);
  Off := 0;
  V := CBORDecode(LBytes, Off);
  Chk('Map {"temp":23}: Kind = ckMap',    V.Kind = ckMap);
  Chk('Map {"temp":23}: key = "temp"',    V.MapKeys[0].TextVal = 'temp');
  Chk('Map {"temp":23}: value = 23',      V.MapValues[0].UIntVal = 23);
  V.Free;

  // Offset advances correctly through a sequence: 0, true, "x"
  // 00 f5 6178
  LBytes := TBytes.Create($00, $F5, $61, $78);
  Off := 0;
  V := CBORDecode(LBytes, Off); Chk('Seq: first = UInt 0',   V.UIntVal = 0);     V.Free;
  V := CBORDecode(LBytes, Off); Chk('Seq: second = bool true', V.BoolVal = True); V.Free;
  V := CBORDecode(LBytes, Off); Chk('Seq: third = text "x"', V.TextVal = 'x');   V.Free;
  Chk('Seq: offset consumed all 4 bytes', Off = 4);
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== CBOR Codec Test ===');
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
