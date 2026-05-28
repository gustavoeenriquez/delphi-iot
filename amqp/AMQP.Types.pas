unit AMQP.Types;

(*
  AMQP 1.0 type system (ISO/IEC 19464).
  All multi-byte integers are big-endian on the wire.
*)

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections;

type
  TAMQPKind = (
    akNull, akBoolean, akUByte, akUShort, akUInt, akULong,
    akByte, akShort, akInt, akLong, akFloat, akDouble,
    akChar, akTimestamp, akUUID,
    akBinary, akString, akSymbol,
    akList, akMap, akArray, akDescribed
  );

  TAMQPValue = class
  public
    Kind:      TAMQPKind;
    BoolVal:   Boolean;
    UByteVal:  Byte;
    UShortVal: Word;
    UIntVal:   Cardinal;
    ULongVal:  UInt64;
    ByteVal:   ShortInt;
    ShortVal:  SmallInt;
    IntVal:    Integer;
    LongVal:   Int64;
    F32Val:    Single;
    F64Val:    Double;
    CharVal:   WideChar;
    TsVal:     Int64;   // milliseconds since Unix epoch
    UUIDVal:   TBytes;
    BinVal:    TBytes;
    StrVal:    string;
    SymVal:    string;
    Items:     TObjectList<TAMQPValue>;  // list / array items
    Keys:      TObjectList<TAMQPValue>;  // map keys
    Vals:      TObjectList<TAMQPValue>;  // map values
    Descriptor: TAMQPValue;             // described: ulong code
    Payload:    TAMQPValue;             // described: the actual value

    constructor Create(AKind: TAMQPKind = akNull);
    destructor  Destroy; override;

    class function Null_:  TAMQPValue; static;
    class function Bool_(AVal: Boolean): TAMQPValue; static;
    class function UByte_(AVal: Byte): TAMQPValue; static;
    class function UShort_(AVal: Word): TAMQPValue; static;
    class function UInt_(AVal: Cardinal): TAMQPValue; static;
    class function ULong_(AVal: UInt64): TAMQPValue; static;
    class function Int_(AVal: Integer): TAMQPValue; static;
    class function Long_(AVal: Int64): TAMQPValue; static;
    class function Str_(const AVal: string): TAMQPValue; static;
    class function Sym_(const AVal: string): TAMQPValue; static;
    class function Bin_(const AVal: TBytes): TAMQPValue; static;
    class function Ts_(AVal: Int64): TAMQPValue; static;
    class function NewList: TAMQPValue; static;
    class function NewMap:  TAMQPValue; static;
  end;

// ── Big-endian I/O ─────────────────────────────────────────────────────────

procedure AppU8(var B: TBytes; V: Byte);
procedure AppU16(var B: TBytes; V: Word);
procedure AppU32(var B: TBytes; V: Cardinal);
procedure AppU64(var B: TBytes; V: UInt64);
procedure AppBytes(var B: TBytes; const Src: TBytes);
function  RdU8(const B: TBytes; var O: Integer): Byte;
function  RdU16(const B: TBytes; var O: Integer): Word;
function  RdU32(const B: TBytes; var O: Integer): Cardinal;
function  RdU64(const B: TBytes; var O: Integer): UInt64;

// ── Type encode / decode ───────────────────────────────────────────────────

// Encode AVal into B; caller retains ownership of AVal
procedure AMQPEncode(var B: TBytes; AVal: TAMQPValue);

// Decode one value from B at offset O; returns new owned instance
function  AMQPDecode(const B: TBytes; var O: Integer): TAMQPValue;

// Encode open-array items as AMQP list; caller owns items (not freed here)
procedure AMQPEncodeList(var B: TBytes; const AItems: array of TAMQPValue);

// ── List accessors (handle both akList and akDescribed-with-list) ──────────

function ListItem(AList: TAMQPValue; AIdx: Integer): TAMQPValue;
function ListCount(AList: TAMQPValue): Integer;
function ListULong(AList: TAMQPValue; AIdx: Integer): UInt64;
function ListUInt(AList: TAMQPValue; AIdx: Integer): Cardinal;
function ListWord(AList: TAMQPValue; AIdx: Integer): Word;
function ListStr(AList: TAMQPValue; AIdx: Integer): string;
function ListBool(AList: TAMQPValue; AIdx: Integer): Boolean;
function ListBin(AList: TAMQPValue; AIdx: Integer): TBytes;

implementation

// ── Big-endian helpers ─────────────────────────────────────────────────────

procedure AppU8(var B: TBytes; V: Byte);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 1); B[N] := V;
end;

procedure AppU16(var B: TBytes; V: Word);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 2);
  B[N] := V shr 8; B[N+1] := V and $FF;
end;

procedure AppU32(var B: TBytes; V: Cardinal);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 4);
  B[N]   := (V shr 24) and $FF; B[N+1] := (V shr 16) and $FF;
  B[N+2] := (V shr 8)  and $FF; B[N+3] :=  V and $FF;
end;

procedure AppU64(var B: TBytes; V: UInt64);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 8);
  B[N]   := (V shr 56) and $FF; B[N+1] := (V shr 48) and $FF;
  B[N+2] := (V shr 40) and $FF; B[N+3] := (V shr 32) and $FF;
  B[N+4] := (V shr 24) and $FF; B[N+5] := (V shr 16) and $FF;
  B[N+6] := (V shr 8)  and $FF; B[N+7] :=  V and $FF;
end;

procedure AppBytes(var B: TBytes; const Src: TBytes);
var N, L: Integer;
begin
  L := Length(Src);
  if L = 0 then Exit;
  N := Length(B); SetLength(B, N + L);
  Move(Src[0], B[N], L);
end;

function RdU8(const B: TBytes; var O: Integer): Byte;
begin
  Result := B[O]; Inc(O);
end;

function RdU16(const B: TBytes; var O: Integer): Word;
begin
  Result := (Word(B[O]) shl 8) or B[O+1]; Inc(O, 2);
end;

function RdU32(const B: TBytes; var O: Integer): Cardinal;
begin
  Result := (Cardinal(B[O]) shl 24) or (Cardinal(B[O+1]) shl 16) or
            (Cardinal(B[O+2]) shl 8) or B[O+3];
  Inc(O, 4);
end;

function RdU64(const B: TBytes; var O: Integer): UInt64;
begin
  Result := (UInt64(B[O]) shl 56) or (UInt64(B[O+1]) shl 48) or
            (UInt64(B[O+2]) shl 40) or (UInt64(B[O+3]) shl 32) or
            (UInt64(B[O+4]) shl 24) or (UInt64(B[O+5]) shl 16) or
            (UInt64(B[O+6]) shl 8)  or B[O+7];
  Inc(O, 8);
end;

// ── TAMQPValue ─────────────────────────────────────────────────────────────

constructor TAMQPValue.Create(AKind: TAMQPKind);
begin
  inherited Create;
  Kind := AKind;
  case AKind of
    akList, akArray:
      Items := TObjectList<TAMQPValue>.Create(True);
    akMap: begin
      Keys := TObjectList<TAMQPValue>.Create(True);
      Vals := TObjectList<TAMQPValue>.Create(True);
    end;
  end;
end;

destructor TAMQPValue.Destroy;
begin
  Items.Free;
  Keys.Free; Vals.Free;
  Descriptor.Free;
  Payload.Free;
  inherited;
end;

class function TAMQPValue.Null_: TAMQPValue;
begin Result := TAMQPValue.Create(akNull); end;

class function TAMQPValue.Bool_(AVal: Boolean): TAMQPValue;
begin Result := TAMQPValue.Create(akBoolean); Result.BoolVal := AVal; end;

class function TAMQPValue.UByte_(AVal: Byte): TAMQPValue;
begin Result := TAMQPValue.Create(akUByte); Result.UByteVal := AVal; end;

class function TAMQPValue.UShort_(AVal: Word): TAMQPValue;
begin Result := TAMQPValue.Create(akUShort); Result.UShortVal := AVal; end;

class function TAMQPValue.UInt_(AVal: Cardinal): TAMQPValue;
begin Result := TAMQPValue.Create(akUInt); Result.UIntVal := AVal; end;

class function TAMQPValue.ULong_(AVal: UInt64): TAMQPValue;
begin Result := TAMQPValue.Create(akULong); Result.ULongVal := AVal; end;

class function TAMQPValue.Int_(AVal: Integer): TAMQPValue;
begin Result := TAMQPValue.Create(akInt); Result.IntVal := AVal; end;

class function TAMQPValue.Long_(AVal: Int64): TAMQPValue;
begin Result := TAMQPValue.Create(akLong); Result.LongVal := AVal; end;

class function TAMQPValue.Str_(const AVal: string): TAMQPValue;
begin Result := TAMQPValue.Create(akString); Result.StrVal := AVal; end;

class function TAMQPValue.Sym_(const AVal: string): TAMQPValue;
begin Result := TAMQPValue.Create(akSymbol); Result.SymVal := AVal; end;

class function TAMQPValue.Bin_(const AVal: TBytes): TAMQPValue;
begin Result := TAMQPValue.Create(akBinary); Result.BinVal := AVal; end;

class function TAMQPValue.Ts_(AVal: Int64): TAMQPValue;
begin Result := TAMQPValue.Create(akTimestamp); Result.TsVal := AVal; end;

class function TAMQPValue.NewList: TAMQPValue;
begin Result := TAMQPValue.Create(akList); end;

class function TAMQPValue.NewMap: TAMQPValue;
begin Result := TAMQPValue.Create(akMap); end;

// ── AMQPEncode ─────────────────────────────────────────────────────────────

procedure AMQPEncode(var B: TBytes; AVal: TAMQPValue);
var
  LBuf:  TBytes;
  LUTF8: TBytes;
  LSize: Integer;
  LCnt:  Integer;
  N, I:  Integer;
begin
  if AVal = nil then begin AppU8(B, $40); Exit; end;

  case AVal.Kind of
    akNull:    AppU8(B, $40);
    akBoolean: if AVal.BoolVal then AppU8(B, $41) else AppU8(B, $42);

    akUByte:  begin AppU8(B, $50); AppU8(B, AVal.UByteVal); end;
    akUShort: begin AppU8(B, $60); AppU16(B, AVal.UShortVal); end;

    akUInt:
      if AVal.UIntVal = 0 then AppU8(B, $43)
      else if AVal.UIntVal <= $FF then begin AppU8(B, $52); AppU8(B, Byte(AVal.UIntVal)); end
      else begin AppU8(B, $70); AppU32(B, AVal.UIntVal); end;

    akULong:
      if AVal.ULongVal = 0 then AppU8(B, $44)
      else if AVal.ULongVal <= $FF then begin AppU8(B, $53); AppU8(B, Byte(AVal.ULongVal)); end
      else begin AppU8(B, $80); AppU64(B, AVal.ULongVal); end;

    akByte:  begin AppU8(B, $51); AppU8(B, Byte(AVal.ByteVal)); end;
    akShort: begin AppU8(B, $61); AppU16(B, Word(AVal.ShortVal)); end;

    akInt:
      if (AVal.IntVal >= -128) and (AVal.IntVal <= 127) then begin
        AppU8(B, $54); AppU8(B, Byte(ShortInt(AVal.IntVal)));
      end else begin
        AppU8(B, $71); AppU32(B, Cardinal(AVal.IntVal));
      end;

    akLong:
      if (AVal.LongVal >= -128) and (AVal.LongVal <= 127) then begin
        AppU8(B, $55); AppU8(B, Byte(ShortInt(AVal.LongVal)));
      end else begin
        AppU8(B, $81); AppU64(B, UInt64(AVal.LongVal));
      end;

    akFloat: begin
      var LBits32: Cardinal;
      Move(AVal.F32Val, LBits32, 4);
      AppU8(B, $72); AppU32(B, LBits32);
    end;

    akDouble: begin
      var LBits64: UInt64;
      Move(AVal.F64Val, LBits64, 8);
      AppU8(B, $82); AppU64(B, LBits64);
    end;

    akTimestamp: begin AppU8(B, $83); AppU64(B, UInt64(AVal.TsVal)); end;

    akChar: begin AppU8(B, $73); AppU32(B, Cardinal(Ord(AVal.CharVal))); end;

    akUUID: begin
      AppU8(B, $98);
      N := Length(B); SetLength(B, N + 16);
      if Length(AVal.UUIDVal) >= 16 then Move(AVal.UUIDVal[0], B[N], 16);
    end;

    akBinary: begin
      LSize := Length(AVal.BinVal);
      if LSize <= $FF then begin AppU8(B, $A0); AppU8(B, Byte(LSize)); end
      else begin AppU8(B, $B0); AppU32(B, Cardinal(LSize)); end;
      N := Length(B); SetLength(B, N + LSize);
      if LSize > 0 then Move(AVal.BinVal[0], B[N], LSize);
    end;

    akString: begin
      LUTF8 := TEncoding.UTF8.GetBytes(AVal.StrVal);
      LSize := Length(LUTF8);
      if LSize <= $FF then begin AppU8(B, $A1); AppU8(B, Byte(LSize)); end
      else begin AppU8(B, $B1); AppU32(B, Cardinal(LSize)); end;
      N := Length(B); SetLength(B, N + LSize);
      if LSize > 0 then Move(LUTF8[0], B[N], LSize);
    end;

    akSymbol: begin
      LUTF8 := TEncoding.ASCII.GetBytes(AVal.SymVal);
      LSize := Length(LUTF8);
      if LSize <= $FF then begin AppU8(B, $A3); AppU8(B, Byte(LSize)); end
      else begin AppU8(B, $B3); AppU32(B, Cardinal(LSize)); end;
      N := Length(B); SetLength(B, N + LSize);
      if LSize > 0 then Move(LUTF8[0], B[N], LSize);
    end;

    akList: begin
      if (AVal.Items = nil) or (AVal.Items.Count = 0) then begin
        AppU8(B, $45); Exit;
      end;
      LBuf := nil; LCnt := AVal.Items.Count;
      for I := 0 to LCnt - 1 do AMQPEncode(LBuf, AVal.Items[I]);
      LSize := Length(LBuf);
      if (LSize + 1 <= $FF) and (LCnt <= $FF) then begin
        AppU8(B, $C0); AppU8(B, Byte(LSize + 1)); AppU8(B, Byte(LCnt));
      end else begin
        AppU8(B, $D0); AppU32(B, Cardinal(LSize + 4)); AppU32(B, Cardinal(LCnt));
      end;
      AppBytes(B, LBuf);
    end;

    akMap: begin
      LBuf := nil; LCnt := 0;
      if AVal.Keys <> nil then
        for I := 0 to AVal.Keys.Count - 1 do begin
          AMQPEncode(LBuf, AVal.Keys[I]);
          AMQPEncode(LBuf, AVal.Vals[I]);
          Inc(LCnt, 2);
        end;
      LSize := Length(LBuf);
      if (LSize + 1 <= $FF) and (LCnt <= $FF) then begin
        AppU8(B, $C1); AppU8(B, Byte(LSize + 1)); AppU8(B, Byte(LCnt));
      end else begin
        AppU8(B, $D1); AppU32(B, Cardinal(LSize + 4)); AppU32(B, Cardinal(LCnt));
      end;
      AppBytes(B, LBuf);
    end;

    akDescribed: begin
      AppU8(B, $00);
      AMQPEncode(B, AVal.Descriptor);
      AMQPEncode(B, AVal.Payload);
    end;
  end;
end;

// ── AMQPDecode ─────────────────────────────────────────────────────────────

function AMQPDecode(const B: TBytes; var O: Integer): TAMQPValue;
var
  LTag:  Byte;
  LS8:   Byte;
  LS32:  Cardinal;
  LC8:   Byte;
  LC32:  Cardinal;
  LEnd:  Integer;
  LUTF8: TBytes;
  I:     Integer;
begin
  LTag := RdU8(B, O);
  case LTag of
    $40: Result := TAMQPValue.Null_;
    $41: Result := TAMQPValue.Bool_(True);
    $42: Result := TAMQPValue.Bool_(False);
    $56: Result := TAMQPValue.Bool_(RdU8(B, O) <> 0);
    $43: Result := TAMQPValue.UInt_(0);
    $44: Result := TAMQPValue.ULong_(0);
    $45: Result := TAMQPValue.NewList;        // list0 = empty list

    $50: Result := TAMQPValue.UByte_(RdU8(B, O));
    $60: Result := TAMQPValue.UShort_(RdU16(B, O));
    $52: Result := TAMQPValue.UInt_(RdU8(B, O));       // smalluint
    $70: Result := TAMQPValue.UInt_(RdU32(B, O));
    $53: Result := TAMQPValue.ULong_(RdU8(B, O));      // smallulong
    $80: Result := TAMQPValue.ULong_(RdU64(B, O));

    $51: begin Result := TAMQPValue.Create(akByte);  Result.ByteVal  := ShortInt(RdU8(B, O)); end;
    $61: begin Result := TAMQPValue.Create(akShort); Result.ShortVal := SmallInt(RdU16(B, O)); end;
    $54: Result := TAMQPValue.Int_(Integer(ShortInt(RdU8(B, O))));
    $71: Result := TAMQPValue.Int_(Integer(RdU32(B, O)));
    $55: Result := TAMQPValue.Long_(Int64(ShortInt(RdU8(B, O))));
    $81: Result := TAMQPValue.Long_(Int64(RdU64(B, O)));

    $72: begin
           var LB32 := RdU32(B, O);
           Result := TAMQPValue.Create(akFloat);
           Move(LB32, Result.F32Val, 4);
         end;
    $82: begin
           var LB64 := RdU64(B, O);
           Result := TAMQPValue.Create(akDouble);
           Move(LB64, Result.F64Val, 8);
         end;

    $83: Result := TAMQPValue.Ts_(Int64(RdU64(B, O)));
    $73: begin Result := TAMQPValue.Create(akChar); Result.CharVal := WideChar(RdU32(B, O)); end;

    $98: begin
           Result := TAMQPValue.Create(akUUID);
           SetLength(Result.UUIDVal, 16);
           Move(B[O], Result.UUIDVal[0], 16); Inc(O, 16);
         end;

    $A0: begin
           LS8 := RdU8(B, O);
           SetLength(LUTF8, LS8);
           if LS8 > 0 then Move(B[O], LUTF8[0], LS8); Inc(O, LS8);
           Result := TAMQPValue.Bin_(LUTF8);
         end;
    $B0: begin
           LS32 := RdU32(B, O);
           SetLength(LUTF8, LS32);
           if LS32 > 0 then Move(B[O], LUTF8[0], LS32); Inc(O, LS32);
           Result := TAMQPValue.Bin_(LUTF8);
         end;

    $A1: begin
           LS8 := RdU8(B, O);
           SetLength(LUTF8, LS8);
           if LS8 > 0 then Move(B[O], LUTF8[0], LS8); Inc(O, LS8);
           Result := TAMQPValue.Str_(TEncoding.UTF8.GetString(LUTF8));
         end;
    $B1: begin
           LS32 := RdU32(B, O);
           SetLength(LUTF8, LS32);
           if LS32 > 0 then Move(B[O], LUTF8[0], LS32); Inc(O, LS32);
           Result := TAMQPValue.Str_(TEncoding.UTF8.GetString(LUTF8));
         end;

    $A3: begin
           LS8 := RdU8(B, O);
           SetLength(LUTF8, LS8);
           if LS8 > 0 then Move(B[O], LUTF8[0], LS8); Inc(O, LS8);
           Result := TAMQPValue.Sym_(TEncoding.ASCII.GetString(LUTF8));
         end;
    $B3: begin
           LS32 := RdU32(B, O);
           SetLength(LUTF8, LS32);
           if LS32 > 0 then Move(B[O], LUTF8[0], LS32); Inc(O, LS32);
           Result := TAMQPValue.Sym_(TEncoding.ASCII.GetString(LUTF8));
         end;

    $C0: begin  // list8: size includes count byte
           LS8  := RdU8(B, O);  LC8 := RdU8(B, O);
           LEnd := O + Integer(LS8) - 1;
           Result := TAMQPValue.NewList;
           for I := 0 to Integer(LC8) - 1 do begin
             if O >= LEnd then Break;
             Result.Items.Add(AMQPDecode(B, O));
           end;
           O := LEnd;
         end;
    $D0: begin  // list32: size includes count dword
           LS32 := RdU32(B, O); LC32 := RdU32(B, O);
           LEnd := O + Integer(LS32) - 4;
           Result := TAMQPValue.NewList;
           for I := 0 to Integer(LC32) - 1 do begin
             if O >= LEnd then Break;
             Result.Items.Add(AMQPDecode(B, O));
           end;
           O := LEnd;
         end;

    $C1: begin  // map8
           LS8  := RdU8(B, O); LC8 := RdU8(B, O);
           LEnd := O + Integer(LS8) - 1;
           Result := TAMQPValue.NewMap;
           I := 0;
           while (I < Integer(LC8) div 2) and (O < LEnd) do begin
             Result.Keys.Add(AMQPDecode(B, O));
             Result.Vals.Add(AMQPDecode(B, O));
             Inc(I);
           end;
           O := LEnd;
         end;
    $D1: begin  // map32
           LS32 := RdU32(B, O); LC32 := RdU32(B, O);
           LEnd := O + Integer(LS32) - 4;
           Result := TAMQPValue.NewMap;
           I := 0;
           while (I < Integer(LC32) div 2) and (O < LEnd) do begin
             Result.Keys.Add(AMQPDecode(B, O));
             Result.Vals.Add(AMQPDecode(B, O));
             Inc(I);
           end;
           O := LEnd;
         end;

    $00: begin  // described
           var LDesc := AMQPDecode(B, O);
           var LPay  := AMQPDecode(B, O);
           Result := TAMQPValue.Create(akDescribed);
           Result.Descriptor := LDesc;
           Result.Payload    := LPay;
         end;

    else Result := TAMQPValue.Null_;  // unknown format code — skip gracefully
  end;
end;

// ── AMQPEncodeList ─────────────────────────────────────────────────────────

procedure AMQPEncodeList(var B: TBytes; const AItems: array of TAMQPValue);
var
  LBuf:  TBytes;
  LCnt:  Integer;
  LSize: Integer;
  I:     Integer;
begin
  LCnt := Length(AItems);
  if LCnt = 0 then begin AppU8(B, $45); Exit; end;
  LBuf := nil;
  for I := 0 to LCnt - 1 do AMQPEncode(LBuf, AItems[I]);
  LSize := Length(LBuf);
  if (LSize + 1 <= $FF) and (LCnt <= $FF) then begin
    AppU8(B, $C0); AppU8(B, Byte(LSize + 1)); AppU8(B, Byte(LCnt));
  end else begin
    AppU8(B, $D0); AppU32(B, Cardinal(LSize + 4)); AppU32(B, Cardinal(LCnt));
  end;
  AppBytes(B, LBuf);
end;

// ── List accessors ─────────────────────────────────────────────────────────

function GetListItems(AList: TAMQPValue): TObjectList<TAMQPValue>;
begin
  if AList = nil then Exit(nil);
  case AList.Kind of
    akList:  Result := AList.Items;
    akDescribed:
      if (AList.Payload <> nil) and (AList.Payload.Kind = akList) then
        Result := AList.Payload.Items
      else
        Result := nil;
    else Result := nil;
  end;
end;

function ListCount(AList: TAMQPValue): Integer;
var L: TObjectList<TAMQPValue>;
begin
  L := GetListItems(AList);
  if L = nil then Result := 0 else Result := L.Count;
end;

function ListItem(AList: TAMQPValue; AIdx: Integer): TAMQPValue;
var L: TObjectList<TAMQPValue>;
begin
  L := GetListItems(AList);
  if (L = nil) or (AIdx < 0) or (AIdx >= L.Count) then Exit(nil);
  Result := L[AIdx];
end;

function ListULong(AList: TAMQPValue; AIdx: Integer): UInt64;
var V: TAMQPValue;
begin
  V := ListItem(AList, AIdx);
  if V = nil then Exit(0);
  case V.Kind of
    akULong:  Result := V.ULongVal;
    akUInt:   Result := V.UIntVal;
    akUShort: Result := V.UShortVal;
    akUByte:  Result := V.UByteVal;
    else      Result := 0;
  end;
end;

function ListUInt(AList: TAMQPValue; AIdx: Integer): Cardinal;
begin Result := Cardinal(ListULong(AList, AIdx)); end;

function ListWord(AList: TAMQPValue; AIdx: Integer): Word;
begin Result := Word(ListULong(AList, AIdx)); end;

function ListStr(AList: TAMQPValue; AIdx: Integer): string;
var V: TAMQPValue;
begin
  V := ListItem(AList, AIdx);
  if V = nil then Exit('');
  case V.Kind of
    akString: Result := V.StrVal;
    akSymbol: Result := V.SymVal;
    else      Result := '';
  end;
end;

function ListBool(AList: TAMQPValue; AIdx: Integer): Boolean;
var V: TAMQPValue;
begin
  V := ListItem(AList, AIdx);
  Result := (V <> nil) and (V.Kind = akBoolean) and V.BoolVal;
end;

function ListBin(AList: TAMQPValue; AIdx: Integer): TBytes;
var V: TAMQPValue;
begin
  V := ListItem(AList, AIdx);
  if (V <> nil) and (V.Kind = akBinary) then Result := V.BinVal
  else Result := nil;
end;

end.
