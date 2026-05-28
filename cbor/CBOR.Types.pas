unit CBOR.Types;

(*
  CBOR (RFC 7049 / RFC 8949) codec for Delphi.

  Wire format:
    Each item starts with a 1-byte initial byte:
      bits 7-5  major type  (0-7)
      bits 4-0  additional info (argument)
    Additional info:
      0-23   value embedded directly
      24     1 following byte  (uint8  argument)
      25     2 following bytes (uint16 big-endian)
      26     4 following bytes (uint32 big-endian)
      27     8 following bytes (uint64 big-endian)
      31     indefinite length (break = 0xFF)

  Major types:
    0  Unsigned integer
    1  Negative integer   value = -1 - N
    2  Byte string
    3  Text string (UTF-8)
    4  Array
    5  Map (pairs of key,value items)
    6  Tag  (tag number + 1 data item)
    7  Simple / float
       additional 20 = false, 21 = true, 22 = null, 23 = undefined
       additional 25 = float16, 26 = float32, 27 = float64

  TCBORValue is a tree node (heap-allocated, owns its children).
  Call Free on the root to release the entire tree.

  Low-level helpers work with raw TBytes and are composable:
    CBORHead(major, info)   -> initial byte(s) encoding the argument
    CBOREncodeUInt/NInt/... -> encode a single item
    CBOREncodeArray/Map     -> pack pre-encoded items

  High-level:
    CBOREncode(TCBORValue)  -> TBytes   (does not free value)
    CBORDecode(bytes, off)  -> TCBORValue  (caller owns result)
*)

interface

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.Generics.Collections;

type
  ECBORError = class(Exception);

  TCBORValueKind = (
    ckNull, ckUndefined, ckBool,
    ckUInt, ckNInt,
    ckBytes, ckText,
    ckArray, ckMap,
    ckFloat,
    ckTag
  );

  TCBORValue = class
  public
    Kind:       TCBORValueKind;
    // Primitive payload (whichever is relevant for Kind)
    BoolVal:    Boolean;
    UIntVal:    UInt64;
    NIntVal:    UInt64;      // value = -1 - NIntVal
    BytesVal:   TBytes;
    TextVal:    string;
    FloatVal:   Double;
    // Tag
    TagNum:     UInt64;
    TagContent: TCBORValue;  // owned
    // Composite
    ArrayItems: TList<TCBORValue>;  // owned; for ckArray
    MapKeys:    TList<TCBORValue>;  // owned; for ckMap
    MapValues:  TList<TCBORValue>;  // owned; for ckMap

    destructor Destroy; override;

    // Signed integer regardless of whether Kind=ckUInt or ckNInt
    function AsInt64: Int64;
    // Float (promotes integer kinds too)
    function AsFloat: Double;
    // Number of items (array length or map pair count)
    function ItemCount: Integer;
  end;

// ── Head / argument encoding ──────────────────────────────────────────────────

// Encode a CBOR head: major type 0..7 + 64-bit argument.
function CBORHead(AMajor: Byte; AArg: UInt64): TBytes;

// ── Primitive encode ──────────────────────────────────────────────────────────

function CBOREncodeNull:              TBytes;
function CBOREncodeUndefined:         TBytes;
function CBOREncodeBool(AVal: Boolean): TBytes;
function CBOREncodeUInt(AVal: UInt64):  TBytes;
function CBOREncodeNInt(AVal: Int64):   TBytes;  // AVal must be <= -1
function CBOREncodeBytes(const AVal: TBytes): TBytes;
function CBOREncodeText(const AVal: string):  TBytes;
function CBOREncodeFloat32(AVal: Single):  TBytes;
function CBOREncodeFloat64(AVal: Double):  TBytes;
function CBOREncodeTag(ATagNum: UInt64; const AContent: TBytes): TBytes;

// ── Composite encode (from pre-encoded items) ─────────────────────────────────

// Pack N pre-encoded items into a CBOR array.
function CBOREncodeArray(const AItems: array of TBytes): TBytes;

// Pack N pre-encoded key-value pairs into a CBOR map.
// APairs must have an even number of elements: [k0,v0, k1,v1, ...].
function CBOREncodeMap(const APairs: array of TBytes): TBytes;

// ── High-level encode / decode ────────────────────────────────────────────────

function CBOREncode(AValue: TCBORValue): TBytes;
function CBORDecode(const AData: TBytes; var AOffset: Integer): TCBORValue;

// ── Byte-array helpers ────────────────────────────────────────────────────────

function CBORConcat(const A, B: TBytes): TBytes; overload;
function CBORConcat(const AParts: array of TBytes): TBytes; overload;

// Hex-encode bytes for test assertions (lowercase, no separators).
function BytesToHex(const ABytes: TBytes): string;

implementation

// ── TCBORValue ────────────────────────────────────────────────────────────────

destructor TCBORValue.Destroy;
var
  I: Integer;
begin
  TagContent.Free;
  if Assigned(ArrayItems) then
  begin
    for I := 0 to ArrayItems.Count - 1 do ArrayItems[I].Free;
    ArrayItems.Free;
  end;
  if Assigned(MapKeys) then
  begin
    for I := 0 to MapKeys.Count - 1 do MapKeys[I].Free;
    MapKeys.Free;
  end;
  if Assigned(MapValues) then
  begin
    for I := 0 to MapValues.Count - 1 do MapValues[I].Free;
    MapValues.Free;
  end;
  inherited;
end;

function TCBORValue.AsInt64: Int64;
begin
  case Kind of
    ckUInt: Result := Int64(UIntVal);
    ckNInt: Result := -1 - Int64(NIntVal);
    else    Result := 0;
  end;
end;

function TCBORValue.AsFloat: Double;
begin
  case Kind of
    ckFloat: Result := FloatVal;
    ckUInt:  Result := UIntVal;
    ckNInt:  Result := AsInt64;
    else     Result := 0;
  end;
end;

function TCBORValue.ItemCount: Integer;
begin
  if Assigned(ArrayItems) then Result := ArrayItems.Count
  else if Assigned(MapKeys) then Result := MapKeys.Count
  else Result := 0;
end;

// ── Helpers ───────────────────────────────────────────────────────────────────

function CBORConcat(const A, B: TBytes): TBytes;
var
  LA, LB: Integer;
begin
  LA := Length(A);
  LB := Length(B);
  SetLength(Result, LA + LB);
  if LA > 0 then Move(A[0], Result[0], LA);
  if LB > 0 then Move(B[0], Result[LA], LB);
end;

function CBORConcat(const AParts: array of TBytes): TBytes;
var
  LTotal, LOffset, I: Integer;
begin
  LTotal := 0;
  for I := 0 to High(AParts) do Inc(LTotal, Length(AParts[I]));
  SetLength(Result, LTotal);
  LOffset := 0;
  for I := 0 to High(AParts) do
  begin
    if Length(AParts[I]) > 0 then
      Move(AParts[I][0], Result[LOffset], Length(AParts[I]));
    Inc(LOffset, Length(AParts[I]));
  end;
end;

function BytesToHex(const ABytes: TBytes): string;
const
  HEX: array[0..15] of Char = '0123456789abcdef';
var
  I: Integer;
begin
  SetLength(Result, Length(ABytes) * 2);
  for I := 0 to Length(ABytes) - 1 do
  begin
    Result[1 + I * 2]     := HEX[(ABytes[I] shr 4) and $F];
    Result[1 + I * 2 + 1] := HEX[ABytes[I] and $F];
  end;
end;

// ── Head encoding ─────────────────────────────────────────────────────────────

function CBORHead(AMajor: Byte; AArg: UInt64): TBytes;
var
  LMT: Byte;
  I:   Integer;
begin
  LMT := (AMajor and 7) shl 5;
  if AArg <= 23 then
  begin
    SetLength(Result, 1);
    Result[0] := LMT or Byte(AArg);
  end
  else if AArg <= $FF then
  begin
    SetLength(Result, 2);
    Result[0] := LMT or 24;
    Result[1] := Byte(AArg);
  end
  else if AArg <= $FFFF then
  begin
    SetLength(Result, 3);
    Result[0] := LMT or 25;
    Result[1] := (AArg shr 8) and $FF;
    Result[2] := AArg and $FF;
  end
  else if AArg <= $FFFFFFFF then
  begin
    SetLength(Result, 5);
    Result[0] := LMT or 26;
    for I := 1 to 4 do
      Result[I] := (AArg shr (32 - I * 8)) and $FF;
  end
  else
  begin
    SetLength(Result, 9);
    Result[0] := LMT or 27;
    for I := 1 to 8 do
      Result[I] := (AArg shr (64 - I * 8)) and $FF;
  end;
end;

// ── Primitive encode ──────────────────────────────────────────────────────────

function CBOREncodeNull: TBytes;
begin
  Result := TBytes.Create($F6);
end;

function CBOREncodeUndefined: TBytes;
begin
  Result := TBytes.Create($F7);
end;

function CBOREncodeBool(AVal: Boolean): TBytes;
begin
  if AVal then Result := TBytes.Create($F5)
  else         Result := TBytes.Create($F4);
end;

function CBOREncodeUInt(AVal: UInt64): TBytes;
begin
  Result := CBORHead(0, AVal);
end;

function CBOREncodeNInt(AVal: Int64): TBytes;
begin
  if AVal >= 0 then
    raise ECBORError.Create('CBOREncodeNInt: value must be negative');
  // encode -1 - AVal as the argument
  Result := CBORHead(1, UInt64(-1 - AVal));
end;

function CBOREncodeBytes(const AVal: TBytes): TBytes;
begin
  Result := CBORConcat(CBORHead(2, Length(AVal)), AVal);
end;

function CBOREncodeText(const AVal: string): TBytes;
var
  LUTFBytes: TBytes;
begin
  LUTFBytes := TEncoding.UTF8.GetBytes(AVal);
  Result     := CBORConcat(CBORHead(3, Length(LUTFBytes)), LUTFBytes);
end;

function CBOREncodeFloat32(AVal: Single): TBytes;
var
  LBits: LongWord;
begin
  Move(AVal, LBits, 4);
  SetLength(Result, 5);
  Result[0] := $FA;
  Result[1] := (LBits shr 24) and $FF;
  Result[2] := (LBits shr 16) and $FF;
  Result[3] := (LBits shr 8)  and $FF;
  Result[4] := LBits           and $FF;
end;

function CBOREncodeFloat64(AVal: Double): TBytes;
var
  LBits: UInt64;
  I:     Integer;
begin
  Move(AVal, LBits, 8);
  SetLength(Result, 9);
  Result[0] := $FB;
  for I := 1 to 8 do
    Result[I] := (LBits shr (64 - I * 8)) and $FF;
end;

function CBOREncodeTag(ATagNum: UInt64; const AContent: TBytes): TBytes;
begin
  Result := CBORConcat(CBORHead(6, ATagNum), AContent);
end;

// ── Composite encode ──────────────────────────────────────────────────────────

function CBOREncodeArray(const AItems: array of TBytes): TBytes;
var
  LParts: array of TBytes;
  I:      Integer;
begin
  SetLength(LParts, Length(AItems) + 1);
  LParts[0] := CBORHead(4, Length(AItems));
  for I := 0 to High(AItems) do LParts[I + 1] := AItems[I];
  Result := CBORConcat(LParts);
end;

function CBOREncodeMap(const APairs: array of TBytes): TBytes;
var
  LPairCount: Integer;
  LParts:     array of TBytes;
  I:          Integer;
begin
  if Odd(Length(APairs)) then
    raise ECBORError.Create('CBOREncodeMap: APairs must have an even element count');
  LPairCount := Length(APairs) div 2;
  SetLength(LParts, Length(APairs) + 1);
  LParts[0] := CBORHead(5, LPairCount);
  for I := 0 to High(APairs) do LParts[I + 1] := APairs[I];
  Result := CBORConcat(LParts);
end;

// ── High-level encode ─────────────────────────────────────────────────────────

function CBOREncode(AValue: TCBORValue): TBytes;
var
  I:         Integer;
  LItems:    TArray<TBytes>;
  LPairs:    TArray<TBytes>;
begin
  case AValue.Kind of
    ckNull:       Result := CBOREncodeNull;
    ckUndefined:  Result := CBOREncodeUndefined;
    ckBool:       Result := CBOREncodeBool(AValue.BoolVal);
    ckUInt:       Result := CBOREncodeUInt(AValue.UIntVal);
    ckNInt:       Result := CBORHead(1, AValue.NIntVal);
    ckBytes:      Result := CBOREncodeBytes(AValue.BytesVal);
    ckText:       Result := CBOREncodeText(AValue.TextVal);
    ckFloat:      Result := CBOREncodeFloat64(AValue.FloatVal);

    ckArray:
      begin
        SetLength(LItems, AValue.ArrayItems.Count);
        for I := 0 to AValue.ArrayItems.Count - 1 do
          LItems[I] := CBOREncode(AValue.ArrayItems[I]);
        Result := CBOREncodeArray(LItems);
      end;

    ckMap:
      begin
        SetLength(LPairs, AValue.MapKeys.Count * 2);
        for I := 0 to AValue.MapKeys.Count - 1 do
        begin
          LPairs[I * 2]     := CBOREncode(AValue.MapKeys[I]);
          LPairs[I * 2 + 1] := CBOREncode(AValue.MapValues[I]);
        end;
        Result := CBOREncodeMap(LPairs);
      end;

    ckTag:
      Result := CBOREncodeTag(AValue.TagNum, CBOREncode(AValue.TagContent));

    else
      Result := CBOREncodeNull;
  end;
end;

// ── Float16 decode helper ─────────────────────────────────────────────────────

function Float16ToDouble(AHalf: Word): Double;
var
  LExp:  Integer;
  LMant: Integer;
begin
  LExp  := (AHalf shr 10) and $1F;
  LMant := AHalf and $3FF;
  if LExp = 0 then
    Result := LMant * (1.0 / 16777216.0)   // 2^-24
  else if LExp = 31 then
  begin
    if LMant = 0 then Result := Infinity
    else Result := NaN;
  end
  else
    Result := (1 + LMant / 1024.0) * IntPower(2, LExp - 15);
  if (AHalf and $8000) <> 0 then Result := -Result;
end;

// ── Read CBOR argument from stream ────────────────────────────────────────────

function ReadArg(const AData: TBytes; var AOffset: Integer; AAdd: Byte;
                  out AArg: UInt64): Boolean;
var
  I: Integer;
begin
  Result := True;
  if AAdd <= 23 then
    AArg := AAdd
  else if AAdd = 24 then
  begin
    if AOffset >= Length(AData) then Exit(False);
    AArg := AData[AOffset]; Inc(AOffset);
  end
  else if AAdd = 25 then
  begin
    if AOffset + 2 > Length(AData) then Exit(False);
    AArg := (UInt64(AData[AOffset]) shl 8) or AData[AOffset + 1];
    Inc(AOffset, 2);
  end
  else if AAdd = 26 then
  begin
    if AOffset + 4 > Length(AData) then Exit(False);
    AArg := 0;
    for I := 0 to 3 do AArg := (AArg shl 8) or AData[AOffset + I];
    Inc(AOffset, 4);
  end
  else if AAdd = 27 then
  begin
    if AOffset + 8 > Length(AData) then Exit(False);
    AArg := 0;
    for I := 0 to 7 do AArg := (AArg shl 8) or AData[AOffset + I];
    Inc(AOffset, 8);
  end
  else
    AArg := 0;
end;

// ── High-level decode ─────────────────────────────────────────────────────────

function CBORDecode(const AData: TBytes; var AOffset: Integer): TCBORValue;
var
  LByte:      Byte;
  LMajor:     Byte;
  LAdd:       Byte;
  LArg:       UInt64;
  I:          Integer;
  LBits32:    LongWord;
  LBits64:    UInt64;
  LHalf:      Word;
  LKey, LVal: TCBORValue;
begin
  if AOffset >= Length(AData) then
    raise ECBORError.Create('CBORDecode: unexpected end of data');

  LByte  := AData[AOffset]; Inc(AOffset);
  LMajor := LByte shr 5;
  LAdd   := LByte and $1F;

  if not ReadArg(AData, AOffset, LAdd, LArg) then
    raise ECBORError.Create('CBORDecode: truncated argument');

  Result := TCBORValue.Create;
  try
    case LMajor of
      0:  // Unsigned integer
        begin
          Result.Kind    := ckUInt;
          Result.UIntVal := LArg;
        end;

      1:  // Negative integer
        begin
          Result.Kind   := ckNInt;
          Result.NIntVal := LArg;
        end;

      2:  // Byte string
        begin
          Result.Kind := ckBytes;
          if LArg > 0 then
          begin
            if AOffset + Integer(LArg) > Length(AData) then
              raise ECBORError.Create('CBORDecode: byte string truncated');
            SetLength(Result.BytesVal, LArg);
            Move(AData[AOffset], Result.BytesVal[0], LArg);
            Inc(AOffset, LArg);
          end;
        end;

      3:  // Text string (UTF-8)
        begin
          Result.Kind := ckText;
          if LArg > 0 then
          begin
            if AOffset + Integer(LArg) > Length(AData) then
              raise ECBORError.Create('CBORDecode: text string truncated');
            Result.TextVal := TEncoding.UTF8.GetString(AData, AOffset, LArg);
            Inc(AOffset, LArg);
          end;
        end;

      4:  // Array
        begin
          Result.Kind       := ckArray;
          Result.ArrayItems := TList<TCBORValue>.Create;
          for I := 1 to Integer(LArg) do
            Result.ArrayItems.Add(CBORDecode(AData, AOffset));
        end;

      5:  // Map
        begin
          Result.Kind      := ckMap;
          Result.MapKeys   := TList<TCBORValue>.Create;
          Result.MapValues := TList<TCBORValue>.Create;
          for I := 1 to Integer(LArg) do
          begin
            LKey := CBORDecode(AData, AOffset);
            LVal := CBORDecode(AData, AOffset);
            Result.MapKeys.Add(LKey);
            Result.MapValues.Add(LVal);
          end;
        end;

      6:  // Tag
        begin
          Result.Kind       := ckTag;
          Result.TagNum     := LArg;
          Result.TagContent := CBORDecode(AData, AOffset);
        end;

      7:  // Simple / float
        case LAdd of
          20: begin Result.Kind := ckBool; Result.BoolVal := False; end;
          21: begin Result.Kind := ckBool; Result.BoolVal := True;  end;
          22: Result.Kind := ckNull;
          23: Result.Kind := ckUndefined;
          25: // Float16
            begin
              Result.Kind := ckFloat;
              LHalf := Word(LArg);
              Result.FloatVal := Float16ToDouble(LHalf);
            end;
          26: // Float32
            begin
              Result.Kind := ckFloat;
              LBits32 := LongWord(LArg);
              Move(LBits32, Result.FloatVal, 4);  // promote Single -> Double via local var
              var LSingle: Single;
              Move(LBits32, LSingle, 4);
              Result.FloatVal := LSingle;
            end;
          27: // Float64
            begin
              Result.Kind := ckFloat;
              LBits64 := LArg;
              Move(LBits64, Result.FloatVal, 8);
            end;
          else
            Result.Kind := ckUndefined;
        end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

end.
