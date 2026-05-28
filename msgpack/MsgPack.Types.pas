unit MsgPack.Types;

(*
  MessagePack codec (msgpack.org spec).
  Supports all format families:
    nil, bool, uint/int (fixint + 8/16/32/64), float32/64,
    fixstr + str8/16/32, bin8/16/32,
    fixarray + array16/32, fixmap + map16/32,
    fixext1/2/4/8/16 + ext8/16/32.
*)

interface

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.Generics.Collections;

type
  TMsgPackKind = (mkNull, mkBool, mkUInt, mkInt, mkFloat32, mkFloat64,
                  mkStr, mkBin, mkArray, mkMap, mkExt);

  TMsgPackValue = class
  public
    Kind:    TMsgPackKind;
    BoolVal: Boolean;
    UIntVal: UInt64;
    IntVal:  Int64;
    F32Val:  Single;
    F64Val:  Double;
    StrVal:  string;
    BinVal:  TBytes;
    ExtType: ShortInt;   // -128..127 (spec: -128..-1 = predefined, 0..127 = user)
    ExtData: TBytes;
    Items:   TObjectList<TMsgPackValue>;   // mkArray
    Keys:    TObjectList<TMsgPackValue>;   // mkMap keys
    Values:  TObjectList<TMsgPackValue>;   // mkMap values (parallel to Keys)

    destructor Destroy; override;

    function AsInt64: Int64;   // mkUInt or mkInt → Int64
    function AsFloat: Double;  // mkFloat32/64/mkUInt/mkInt → Double
    function ItemCount: Integer; // array length or map pair count
  end;

// ── Low-level encode ──────────────────────────────────────────────────────────

function MPEncodeNil: TBytes;
function MPEncodeBool(AVal: Boolean): TBytes;
function MPEncodeUInt(AVal: UInt64): TBytes;
function MPEncodeInt(AVal: Int64): TBytes;
function MPEncodeFloat32(AVal: Single): TBytes;
function MPEncodeFloat64(AVal: Double): TBytes;
function MPEncodeStr(const AVal: string): TBytes;
function MPEncodeBin(const AData: TBytes): TBytes;
function MPEncodeArray(const AItems: array of TBytes): TBytes;
function MPEncodeMap(const APairs: array of TBytes): TBytes;  // flat: k0,v0,k1,v1,...
function MPEncodeExt(AType: ShortInt; const AData: TBytes): TBytes;

// ── High-level encode / decode ────────────────────────────────────────────────

function MPEncode(AVal: TMsgPackValue): TBytes;
function MPDecode(const AData: TBytes; var AOffset: Integer): TMsgPackValue;

// ── Test helper ───────────────────────────────────────────────────────────────

function BytesToHex(const B: TBytes): string;

implementation

// ── Big-endian I/O helpers ────────────────────────────────────────────────────

procedure WriteU16(var B: TBytes; O: Integer; V: Word);
begin
  B[O]   := (V shr 8) and $FF;
  B[O+1] := V and $FF;
end;

procedure WriteU32(var B: TBytes; O: Integer; V: Cardinal);
begin
  B[O]   := (V shr 24) and $FF;
  B[O+1] := (V shr 16) and $FF;
  B[O+2] := (V shr 8) and $FF;
  B[O+3] := V and $FF;
end;

procedure WriteU64(var B: TBytes; O: Integer; V: UInt64);
begin
  WriteU32(B, O,     Cardinal(V shr 32));
  WriteU32(B, O + 4, Cardinal(V and $FFFFFFFF));
end;

function ReadU16(const B: TBytes; O: Integer): Word;
begin
  Result := (Word(B[O]) shl 8) or B[O+1];
end;

function ReadU32(const B: TBytes; O: Integer): Cardinal;
begin
  Result := (Cardinal(B[O]) shl 24) or (Cardinal(B[O+1]) shl 16) or
            (Cardinal(B[O+2]) shl 8) or B[O+3];
end;

function ReadU64(const B: TBytes; O: Integer): UInt64;
begin
  Result := (UInt64(ReadU32(B, O)) shl 32) or ReadU32(B, O + 4);
end;

// ── TMsgPackValue ─────────────────────────────────────────────────────────────

destructor TMsgPackValue.Destroy;
begin
  Items.Free;
  Keys.Free;
  Values.Free;
  inherited;
end;

function TMsgPackValue.AsInt64: Int64;
begin
  case Kind of
    mkUInt: Result := Int64(UIntVal);
    mkInt:  Result := IntVal;
    else    Result := 0;
  end;
end;

function TMsgPackValue.AsFloat: Double;
begin
  case Kind of
    mkFloat32: Result := F32Val;
    mkFloat64: Result := F64Val;
    mkUInt:    Result := UIntVal;
    mkInt:     Result := IntVal;
    else       Result := 0;
  end;
end;

function TMsgPackValue.ItemCount: Integer;
begin
  case Kind of
    mkArray: Result := IfThen(Assigned(Items),  Items.Count,  0);
    mkMap:   Result := IfThen(Assigned(Keys),   Keys.Count,   0);
    else     Result := 0;
  end;
end;

// ── Encode helpers ────────────────────────────────────────────────────────────

function BytesToHex(const B: TBytes): string;
var I: Integer;
begin
  Result := '';
  for I := 0 to High(B) do
    Result := Result + IntToHex(B[I], 2).ToLower;
end;

// ── Encode functions ──────────────────────────────────────────────────────────

function MPEncodeNil: TBytes;
begin
  Result := TBytes.Create($C0);
end;

function MPEncodeBool(AVal: Boolean): TBytes;
begin
  if AVal then Result := TBytes.Create($C3)
  else         Result := TBytes.Create($C2);
end;

function MPEncodeUInt(AVal: UInt64): TBytes;
begin
  if AVal <= 127 then
  begin
    Result := TBytes.Create(Byte(AVal));
  end
  else if AVal <= $FF then
  begin
    Result := TBytes.Create($CC, Byte(AVal));
  end
  else if AVal <= $FFFF then
  begin
    SetLength(Result, 3);
    Result[0] := $CD;
    WriteU16(Result, 1, Word(AVal));
  end
  else if AVal <= $FFFFFFFF then
  begin
    SetLength(Result, 5);
    Result[0] := $CE;
    WriteU32(Result, 1, Cardinal(AVal));
  end
  else
  begin
    SetLength(Result, 9);
    Result[0] := $CF;
    WriteU64(Result, 1, AVal);
  end;
end;

function MPEncodeInt(AVal: Int64): TBytes;
begin
  if (AVal >= 0) and (AVal <= 127) then
    Result := TBytes.Create(Byte(AVal))
  else if (AVal >= -32) and (AVal < 0) then
    Result := TBytes.Create(Byte(ShortInt(AVal)))
  else if (AVal >= 128) and (AVal <= $FF) then
    Result := TBytes.Create($CC, Byte(AVal))
  else if (AVal >= $100) and (AVal <= $FFFF) then
  begin
    SetLength(Result, 3); Result[0] := $CD;
    WriteU16(Result, 1, Word(AVal));
  end
  else if (AVal >= $10000) and (AVal <= Int64($FFFFFFFF)) then
  begin
    SetLength(Result, 5); Result[0] := $CE;
    WriteU32(Result, 1, Cardinal(AVal));
  end
  else if (AVal >= -128) and (AVal < -32) then
  begin
    Result := TBytes.Create($D0, Byte(ShortInt(AVal)));
  end
  else if (AVal >= -32768) and (AVal < -128) then
  begin
    SetLength(Result, 3); Result[0] := $D1;
    WriteU16(Result, 1, Word(SmallInt(AVal)));
  end
  else if (AVal >= -2147483648) and (AVal < -32768) then
  begin
    SetLength(Result, 5); Result[0] := $D2;
    WriteU32(Result, 1, Cardinal(Integer(AVal)));
  end
  else if AVal > Int64($FFFFFFFF) then
  begin
    // Positive values > UInt32.Max → uint64
    SetLength(Result, 9); Result[0] := $CF;
    WriteU64(Result, 1, UInt64(AVal));
  end
  else
  begin
    // Int64 range
    SetLength(Result, 9); Result[0] := $D3;
    WriteU64(Result, 1, UInt64(AVal));
  end;
end;

function MPEncodeFloat32(AVal: Single): TBytes;
var LBits: Cardinal;
begin
  Move(AVal, LBits, 4);
  SetLength(Result, 5);
  Result[0] := $CA;
  WriteU32(Result, 1, LBits);
end;

function MPEncodeFloat64(AVal: Double): TBytes;
var LBits: UInt64;
begin
  Move(AVal, LBits, 8);
  SetLength(Result, 9);
  Result[0] := $CB;
  WriteU64(Result, 1, LBits);
end;

function MPEncodeStr(const AVal: string): TBytes;
var LUTF8: TBytes; LLen: Integer;
begin
  LUTF8 := TEncoding.UTF8.GetBytes(AVal);
  LLen  := Length(LUTF8);
  if LLen <= 31 then
  begin
    SetLength(Result, 1 + LLen);
    Result[0] := $A0 or Byte(LLen);
    if LLen > 0 then Move(LUTF8[0], Result[1], LLen);
  end
  else if LLen <= $FF then
  begin
    SetLength(Result, 2 + LLen);
    Result[0] := $D9; Result[1] := LLen;
    Move(LUTF8[0], Result[2], LLen);
  end
  else if LLen <= $FFFF then
  begin
    SetLength(Result, 3 + LLen);
    Result[0] := $DA;
    WriteU16(Result, 1, LLen);
    Move(LUTF8[0], Result[3], LLen);
  end
  else
  begin
    SetLength(Result, 5 + LLen);
    Result[0] := $DB;
    WriteU32(Result, 1, LLen);
    Move(LUTF8[0], Result[5], LLen);
  end;
end;

function MPEncodeBin(const AData: TBytes): TBytes;
var LLen: Integer;
begin
  LLen := Length(AData);
  if LLen <= $FF then
  begin
    SetLength(Result, 2 + LLen);
    Result[0] := $C4; Result[1] := LLen;
    if LLen > 0 then Move(AData[0], Result[2], LLen);
  end
  else if LLen <= $FFFF then
  begin
    SetLength(Result, 3 + LLen);
    Result[0] := $C5;
    WriteU16(Result, 1, LLen);
    if LLen > 0 then Move(AData[0], Result[3], LLen);
  end
  else
  begin
    SetLength(Result, 5 + LLen);
    Result[0] := $C6;
    WriteU32(Result, 1, LLen);
    if LLen > 0 then Move(AData[0], Result[5], LLen);
  end;
end;

function MPEncodeArray(const AItems: array of TBytes): TBytes;
var LCount, LTotal, LOffset, I: Integer;
begin
  LCount := Length(AItems);
  LTotal := 0;
  for I := 0 to LCount - 1 do Inc(LTotal, Length(AItems[I]));

  if LCount <= 15 then
  begin
    SetLength(Result, 1 + LTotal);
    Result[0] := $90 or Byte(LCount);
    LOffset := 1;
  end
  else if LCount <= $FFFF then
  begin
    SetLength(Result, 3 + LTotal);
    Result[0] := $DC;
    WriteU16(Result, 1, LCount);
    LOffset := 3;
  end
  else
  begin
    SetLength(Result, 5 + LTotal);
    Result[0] := $DD;
    WriteU32(Result, 1, LCount);
    LOffset := 5;
  end;

  for I := 0 to LCount - 1 do
  begin
    if Length(AItems[I]) > 0 then
    begin
      Move(AItems[I][0], Result[LOffset], Length(AItems[I]));
      Inc(LOffset, Length(AItems[I]));
    end;
  end;
end;

function MPEncodeMap(const APairs: array of TBytes): TBytes;
var LPairs, LTotal, LOffset, I: Integer;
begin
  LPairs := Length(APairs) div 2;
  LTotal := 0;
  for I := 0 to Length(APairs) - 1 do Inc(LTotal, Length(APairs[I]));

  if LPairs <= 15 then
  begin
    SetLength(Result, 1 + LTotal);
    Result[0] := $80 or Byte(LPairs);
    LOffset := 1;
  end
  else if LPairs <= $FFFF then
  begin
    SetLength(Result, 3 + LTotal);
    Result[0] := $DE;
    WriteU16(Result, 1, LPairs);
    LOffset := 3;
  end
  else
  begin
    SetLength(Result, 5 + LTotal);
    Result[0] := $DF;
    WriteU32(Result, 1, LPairs);
    LOffset := 5;
  end;

  for I := 0 to Length(APairs) - 1 do
  begin
    if Length(APairs[I]) > 0 then
    begin
      Move(APairs[I][0], Result[LOffset], Length(APairs[I]));
      Inc(LOffset, Length(APairs[I]));
    end;
  end;
end;

function MPEncodeExt(AType: ShortInt; const AData: TBytes): TBytes;
var LLen: Integer;
begin
  LLen := Length(AData);
  case LLen of
    1:
    begin
      SetLength(Result, 3);
      Result[0] := $D4; Result[1] := Byte(AType); Result[2] := AData[0];
    end;
    2:
    begin
      SetLength(Result, 4);
      Result[0] := $D5; Result[1] := Byte(AType);
      Move(AData[0], Result[2], 2);
    end;
    4:
    begin
      SetLength(Result, 6);
      Result[0] := $D6; Result[1] := Byte(AType);
      Move(AData[0], Result[2], 4);
    end;
    8:
    begin
      SetLength(Result, 10);
      Result[0] := $D7; Result[1] := Byte(AType);
      Move(AData[0], Result[2], 8);
    end;
    16:
    begin
      SetLength(Result, 18);
      Result[0] := $D8; Result[1] := Byte(AType);
      Move(AData[0], Result[2], 16);
    end;
    else
    begin
      if LLen <= $FF then
      begin
        SetLength(Result, 3 + LLen);
        Result[0] := $C7; Result[1] := LLen; Result[2] := Byte(AType);
        if LLen > 0 then Move(AData[0], Result[3], LLen);
      end
      else if LLen <= $FFFF then
      begin
        SetLength(Result, 4 + LLen);
        Result[0] := $C8; WriteU16(Result, 1, LLen); Result[3] := Byte(AType);
        Move(AData[0], Result[4], LLen);
      end
      else
      begin
        SetLength(Result, 6 + LLen);
        Result[0] := $C9; WriteU32(Result, 1, LLen); Result[5] := Byte(AType);
        Move(AData[0], Result[6], LLen);
      end;
    end;
  end;
end;

// ── MPEncode ──────────────────────────────────────────────────────────────────

function MPEncode(AVal: TMsgPackValue): TBytes;
var LItems: TArray<TBytes>; I: Integer;
begin
  case AVal.Kind of
    mkNull:    Result := MPEncodeNil;
    mkBool:    Result := MPEncodeBool(AVal.BoolVal);
    mkUInt:    Result := MPEncodeUInt(AVal.UIntVal);
    mkInt:     Result := MPEncodeInt(AVal.IntVal);
    mkFloat32: Result := MPEncodeFloat32(AVal.F32Val);
    mkFloat64: Result := MPEncodeFloat64(AVal.F64Val);
    mkStr:     Result := MPEncodeStr(AVal.StrVal);
    mkBin:     Result := MPEncodeBin(AVal.BinVal);
    mkArray:
    begin
      SetLength(LItems, AVal.Items.Count);
      for I := 0 to AVal.Items.Count - 1 do
        LItems[I] := MPEncode(AVal.Items[I]);
      Result := MPEncodeArray(LItems);
    end;
    mkMap:
    begin
      SetLength(LItems, AVal.Keys.Count * 2);
      for I := 0 to AVal.Keys.Count - 1 do
      begin
        LItems[I * 2]     := MPEncode(AVal.Keys[I]);
        LItems[I * 2 + 1] := MPEncode(AVal.Values[I]);
      end;
      Result := MPEncodeMap(LItems);
    end;
    mkExt: Result := MPEncodeExt(AVal.ExtType, AVal.ExtData);
  end;
end;

// ── MPDecode ──────────────────────────────────────────────────────────────────

procedure DecodeStr(const B: TBytes; var O: Integer; ALen: Integer;
  AResult: TMsgPackValue);
var LUTF8: TBytes;
begin
  AResult.Kind := mkStr;
  SetLength(LUTF8, ALen);
  if ALen > 0 then Move(B[O], LUTF8[0], ALen);
  Inc(O, ALen);
  AResult.StrVal := TEncoding.UTF8.GetString(LUTF8);
end;

procedure DecodeBin(const B: TBytes; var O: Integer; ALen: Integer;
  AResult: TMsgPackValue);
begin
  AResult.Kind := mkBin;
  SetLength(AResult.BinVal, ALen);
  if ALen > 0 then Move(B[O], AResult.BinVal[0], ALen);
  Inc(O, ALen);
end;

procedure DecodeExt(const B: TBytes; var O: Integer; ALen: Integer;
  AResult: TMsgPackValue);
begin
  AResult.Kind    := mkExt;
  AResult.ExtType := ShortInt(B[O]); Inc(O);
  SetLength(AResult.ExtData, ALen);
  if ALen > 0 then Move(B[O], AResult.ExtData[0], ALen);
  Inc(O, ALen);
end;

function MPDecode(const AData: TBytes; var AOffset: Integer): TMsgPackValue;
var LTag: Byte; LLen: Integer; I: Integer;
begin
  Result := TMsgPackValue.Create;
  LTag := AData[AOffset]; Inc(AOffset);

  // ── Positive fixint $00-$7F ─────────────────────────────────────────────────
  if LTag <= $7F then
  begin
    Result.Kind := mkUInt; Result.UIntVal := LTag; Exit;
  end;

  // ── Negative fixint $E0-$FF ─────────────────────────────────────────────────
  if LTag >= $E0 then
  begin
    Result.Kind := mkInt; Result.IntVal := ShortInt(LTag); Exit;
  end;

  case LTag of
    // Fixmap $80-$8F
    $80..$8F:
    begin
      Result.Kind   := mkMap;
      LLen          := LTag and $0F;
      Result.Keys   := TObjectList<TMsgPackValue>.Create(True);
      Result.Values := TObjectList<TMsgPackValue>.Create(True);
      for I := 0 to LLen - 1 do
      begin
        Result.Keys.Add(MPDecode(AData, AOffset));
        Result.Values.Add(MPDecode(AData, AOffset));
      end;
    end;

    // Fixarray $90-$9F
    $90..$9F:
    begin
      Result.Kind  := mkArray;
      LLen         := LTag and $0F;
      Result.Items := TObjectList<TMsgPackValue>.Create(True);
      for I := 0 to LLen - 1 do
        Result.Items.Add(MPDecode(AData, AOffset));
    end;

    // Fixstr $A0-$BF
    $A0..$BF: DecodeStr(AData, AOffset, LTag and $1F, Result);

    $C0: Result.Kind := mkNull;
    $C2: begin Result.Kind := mkBool; Result.BoolVal := False; end;
    $C3: begin Result.Kind := mkBool; Result.BoolVal := True; end;

    // Bin 8
    $C4: begin LLen := AData[AOffset]; Inc(AOffset); DecodeBin(AData, AOffset, LLen, Result); end;
    // Bin 16
    $C5: begin LLen := ReadU16(AData, AOffset); Inc(AOffset, 2); DecodeBin(AData, AOffset, LLen, Result); end;
    // Bin 32
    $C6: begin LLen := Integer(ReadU32(AData, AOffset)); Inc(AOffset, 4); DecodeBin(AData, AOffset, LLen, Result); end;

    // Ext 8
    $C7: begin LLen := AData[AOffset]; Inc(AOffset); DecodeExt(AData, AOffset, LLen, Result); end;
    // Ext 16
    $C8: begin LLen := ReadU16(AData, AOffset); Inc(AOffset, 2); DecodeExt(AData, AOffset, LLen, Result); end;
    // Ext 32
    $C9: begin LLen := Integer(ReadU32(AData, AOffset)); Inc(AOffset, 4); DecodeExt(AData, AOffset, LLen, Result); end;

    // Float32
    $CA:
    begin
      Result.Kind := mkFloat32;
      var LBits := ReadU32(AData, AOffset); Inc(AOffset, 4);
      Move(LBits, Result.F32Val, 4);
    end;

    // Float64
    $CB:
    begin
      Result.Kind := mkFloat64;
      var LBits := ReadU64(AData, AOffset); Inc(AOffset, 8);
      Move(LBits, Result.F64Val, 8);
    end;

    $CC: begin Result.Kind := mkUInt; Result.UIntVal := AData[AOffset]; Inc(AOffset); end;
    $CD: begin Result.Kind := mkUInt; Result.UIntVal := ReadU16(AData, AOffset); Inc(AOffset, 2); end;
    $CE: begin Result.Kind := mkUInt; Result.UIntVal := ReadU32(AData, AOffset); Inc(AOffset, 4); end;
    $CF: begin Result.Kind := mkUInt; Result.UIntVal := ReadU64(AData, AOffset); Inc(AOffset, 8); end;

    $D0: begin Result.Kind := mkInt; Result.IntVal := ShortInt(AData[AOffset]); Inc(AOffset); end;
    $D1: begin Result.Kind := mkInt; Result.IntVal := SmallInt(ReadU16(AData, AOffset)); Inc(AOffset, 2); end;
    $D2: begin Result.Kind := mkInt; Result.IntVal := Integer(ReadU32(AData, AOffset)); Inc(AOffset, 4); end;
    $D3: begin Result.Kind := mkInt; Result.IntVal := Int64(ReadU64(AData, AOffset)); Inc(AOffset, 8); end;

    // Fixext 1/2/4/8/16
    $D4: DecodeExt(AData, AOffset, 1, Result);
    $D5: DecodeExt(AData, AOffset, 2, Result);
    $D6: DecodeExt(AData, AOffset, 4, Result);
    $D7: DecodeExt(AData, AOffset, 8, Result);
    $D8: DecodeExt(AData, AOffset, 16, Result);

    // Str 8/16/32
    $D9: begin LLen := AData[AOffset]; Inc(AOffset); DecodeStr(AData, AOffset, LLen, Result); end;
    $DA: begin LLen := ReadU16(AData, AOffset); Inc(AOffset, 2); DecodeStr(AData, AOffset, LLen, Result); end;
    $DB: begin LLen := Integer(ReadU32(AData, AOffset)); Inc(AOffset, 4); DecodeStr(AData, AOffset, LLen, Result); end;

    // Array 16/32
    $DC:
    begin
      Result.Kind  := mkArray;
      LLen         := ReadU16(AData, AOffset); Inc(AOffset, 2);
      Result.Items := TObjectList<TMsgPackValue>.Create(True);
      for I := 0 to LLen - 1 do
        Result.Items.Add(MPDecode(AData, AOffset));
    end;
    $DD:
    begin
      Result.Kind  := mkArray;
      LLen         := Integer(ReadU32(AData, AOffset)); Inc(AOffset, 4);
      Result.Items := TObjectList<TMsgPackValue>.Create(True);
      for I := 0 to LLen - 1 do
        Result.Items.Add(MPDecode(AData, AOffset));
    end;

    // Map 16/32
    $DE:
    begin
      Result.Kind   := mkMap;
      LLen          := ReadU16(AData, AOffset); Inc(AOffset, 2);
      Result.Keys   := TObjectList<TMsgPackValue>.Create(True);
      Result.Values := TObjectList<TMsgPackValue>.Create(True);
      for I := 0 to LLen - 1 do
      begin
        Result.Keys.Add(MPDecode(AData, AOffset));
        Result.Values.Add(MPDecode(AData, AOffset));
      end;
    end;
    $DF:
    begin
      Result.Kind   := mkMap;
      LLen          := Integer(ReadU32(AData, AOffset)); Inc(AOffset, 4);
      Result.Keys   := TObjectList<TMsgPackValue>.Create(True);
      Result.Values := TObjectList<TMsgPackValue>.Create(True);
      for I := 0 to LLen - 1 do
      begin
        Result.Keys.Add(MPDecode(AData, AOffset));
        Result.Values.Add(MPDecode(AData, AOffset));
      end;
    end;
  end;
end;

end.
