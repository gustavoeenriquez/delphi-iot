unit Modbus.Codec;

{
  Modbus PDU / ADU encoding and decoding.

  TCP  ADU = MBAP header (7 bytes) + PDU
  RTU  ADU = Unit ID (1 byte) + PDU + CRC16 (2 bytes)

  PDU  = Function Code (1 byte) + Data (variable)
}

interface

uses
  System.SysUtils,
  System.Math,
  Modbus.Types;

type
  // MBAP header (Modbus Application Protocol) — TCP only
  TModbusMBAP = record
    TransactionID: Word;   // echoed back by slave
    ProtocolID:    Word;   // always 0 for Modbus
    Length:        Word;   // bytes following (UnitID + PDU)
    UnitID:        Byte;   // slave address / unit identifier
  end;

  TModbusCodec = class
  public
    // ── CRC16 (Modbus RTU) ─────────────────────────────────────────────────
    class function CRC16(const AData: TBytes): Word;

    // ── PDU builders ──────────────────────────────────────────────────────
    class function BuildReadRequest(AFunctionCode: Byte;
                                    AAddress, ACount: Word): TBytes;
    class function BuildWriteSingleCoil(AAddress: Word; AValue: Boolean): TBytes;
    class function BuildWriteSingleRegister(AAddress, AValue: Word): TBytes;
    class function BuildWriteMultipleCoils(AAddress: Word;
                                           const AValues: TModbusCoils): TBytes;
    class function BuildWriteMultipleRegisters(AAddress: Word;
                                               const AValues: TModbusRegisters): TBytes;

    // ── TCP ADU wrappers ──────────────────────────────────────────────────
    class function WrapTCP(ATransactionID: Word; AUnitID: Byte;
                           const APDU: TBytes): TBytes;
    class function UnwrapTCP(const AFrame: TBytes;
                             out AMBAP: TModbusMBAP): TBytes; // returns PDU

    // ── RTU ADU wrappers ──────────────────────────────────────────────────
    class function WrapRTU(AUnitID: Byte; const APDU: TBytes): TBytes;
    class function UnwrapRTU(const AFrame: TBytes;
                             out AUnitID: Byte): TBytes; // returns PDU, validates CRC

    // ── PDU parsers ───────────────────────────────────────────────────────
    class function ParseResponse(const APDU: TBytes;
                                 AExpectedFC: Byte): TModbusResponse;
  end;

implementation

{ TModbusCodec }

class function TModbusCodec.CRC16(const AData: TBytes): Word;
const
  CRCTable: array[0..255] of Word = (
    $0000,$C0C1,$C181,$0140,$C301,$03C0,$0280,$C241,
    $C601,$06C0,$0780,$C741,$0500,$C5C1,$C481,$0440,
    $CC01,$0CC0,$0D80,$CD41,$0F00,$CFC1,$CE81,$0E40,
    $0A00,$CAC1,$CB81,$0B40,$C901,$09C0,$0880,$C841,
    $D801,$18C0,$1980,$D941,$1B00,$DBC1,$DA81,$1A40,
    $1E00,$DEC1,$DF81,$1F40,$DD01,$1DC0,$1C80,$DC41,
    $1400,$D4C1,$D581,$1540,$D701,$17C0,$1680,$D641,
    $D201,$12C0,$1380,$D341,$1100,$D1C1,$D081,$1040,
    $F001,$30C0,$3180,$F141,$3300,$F3C1,$F281,$3240,
    $3600,$F6C1,$F781,$3740,$F501,$35C0,$3480,$F441,
    $3C00,$FCC1,$FD81,$3D40,$FF01,$3FC0,$3E80,$FE41,
    $FA01,$3AC0,$3B80,$FB41,$3900,$F9C1,$F881,$3840,
    $2800,$E8C1,$E981,$2940,$EB01,$2BC0,$2A80,$EA41,
    $EE01,$2EC0,$2F80,$EF41,$2D00,$EDC1,$EC81,$2C40,
    $E401,$24C0,$2580,$E541,$2700,$E7C1,$E681,$2640,
    $2200,$E2C1,$E381,$2340,$E101,$21C0,$2080,$E041,
    $A001,$60C0,$6180,$A141,$6300,$A3C1,$A281,$6240,
    $6600,$A6C1,$A781,$6740,$A501,$65C0,$6480,$A441,
    $6C00,$ACC1,$AD81,$6D40,$AF01,$6FC0,$6E80,$AE41,
    $AA01,$6AC0,$6B80,$AB41,$6900,$A9C1,$A881,$6840,
    $7800,$B8C1,$B981,$7940,$BB01,$7BC0,$7A80,$BA41,
    $BE01,$7EC0,$7F80,$BF41,$7D00,$BDC1,$BC81,$7C40,
    $B401,$74C0,$7580,$B541,$7700,$B7C1,$B681,$7640,
    $7200,$B2C1,$B381,$7340,$B101,$71C0,$7080,$B041,
    $5000,$90C1,$9181,$5140,$9301,$53C0,$5280,$9241,
    $9601,$56C0,$5780,$9741,$5500,$95C1,$9481,$5440,
    $9C01,$5CC0,$5D80,$9D41,$5F00,$9FC1,$9E81,$5E40,
    $5A00,$9AC1,$9B81,$5B40,$9901,$59C0,$5880,$9841,
    $8801,$48C0,$4980,$8941,$4B00,$8BC1,$8A81,$4A40,
    $4E00,$8EC1,$8F81,$4F40,$8D01,$4DC0,$4C80,$8C41,
    $4400,$84C1,$8581,$4540,$8701,$47C0,$4680,$8641,
    $8201,$42C0,$4380,$8341,$4100,$81C1,$8081,$4040);
var
  I:   Integer;
  Idx: Byte;
begin
  Result := $FFFF;
  for I := 0 to High(AData) do
  begin
    Idx    := Byte(Result xor AData[I]);
    Result := (Result shr 8) xor CRCTable[Idx];
  end;
end;

class function TModbusCodec.BuildReadRequest(AFunctionCode: Byte;
                                              AAddress, ACount: Word): TBytes;
begin
  SetLength(Result, 5);
  Result[0] := AFunctionCode;
  Result[1] := Hi(AAddress);
  Result[2] := Lo(AAddress);
  Result[3] := Hi(ACount);
  Result[4] := Lo(ACount);
end;

class function TModbusCodec.BuildWriteSingleCoil(AAddress: Word;
                                                  AValue: Boolean): TBytes;
begin
  SetLength(Result, 5);
  Result[0] := Byte(mfcWriteSingleCoil);
  Result[1] := Hi(AAddress);
  Result[2] := Lo(AAddress);
  Result[3] := IfThen(AValue, $FF, $00);
  Result[4] := $00;
end;

class function TModbusCodec.BuildWriteSingleRegister(AAddress,
                                                      AValue: Word): TBytes;
begin
  SetLength(Result, 5);
  Result[0] := Byte(mfcWriteSingleRegister);
  Result[1] := Hi(AAddress);
  Result[2] := Lo(AAddress);
  Result[3] := Hi(AValue);
  Result[4] := Lo(AValue);
end;

class function TModbusCodec.BuildWriteMultipleCoils(AAddress: Word;
                                                     const AValues: TModbusCoils): TBytes;
var
  LByteCount: Integer;
  I:          Integer;
  LByteIdx:   Integer;
  LBitIdx:    Integer;
begin
  LByteCount := (Length(AValues) + 7) div 8;
  SetLength(Result, 6 + LByteCount);
  Result[0] := Byte(mfcWriteMultipleCoils);
  Result[1] := Hi(AAddress);
  Result[2] := Lo(AAddress);
  Result[3] := Hi(Word(Length(AValues)));
  Result[4] := Lo(Word(Length(AValues)));
  Result[5] := LByteCount;
  for I := 0 to High(AValues) do
  begin
    LByteIdx := 6 + (I div 8);
    LBitIdx  := I mod 8;
    if AValues[I] then
      Result[LByteIdx] := Result[LByteIdx] or (1 shl LBitIdx);
  end;
end;

class function TModbusCodec.BuildWriteMultipleRegisters(AAddress: Word;
                                                         const AValues: TModbusRegisters): TBytes;
var
  I:         Integer;
  LByteCount: Integer;
begin
  LByteCount := Length(AValues) * 2;
  SetLength(Result, 6 + LByteCount);
  Result[0] := Byte(mfcWriteMultipleRegisters);
  Result[1] := Hi(AAddress);
  Result[2] := Lo(AAddress);
  Result[3] := Hi(Word(Length(AValues)));
  Result[4] := Lo(Word(Length(AValues)));
  Result[5] := LByteCount;
  for I := 0 to High(AValues) do
  begin
    Result[6 + I * 2]     := Hi(AValues[I]);
    Result[6 + I * 2 + 1] := Lo(AValues[I]);
  end;
end;

class function TModbusCodec.WrapTCP(ATransactionID: Word; AUnitID: Byte;
                                     const APDU: TBytes): TBytes;
var
  LLen: Word;
begin
  LLen := 1 + Length(APDU); // UnitID + PDU
  SetLength(Result, 7 + Length(APDU)); // 6 MBAP + 1 UnitID + PDU
  // MBAP
  Result[0] := Hi(ATransactionID);
  Result[1] := Lo(ATransactionID);
  Result[2] := 0; // Protocol ID hi
  Result[3] := 0; // Protocol ID lo
  Result[4] := Hi(LLen);
  Result[5] := Lo(LLen);
  // Unit ID + PDU
  Result[6] := AUnitID;
  if Length(APDU) > 0 then
    Move(APDU[0], Result[7], Length(APDU));
end;

class function TModbusCodec.UnwrapTCP(const AFrame: TBytes;
                                       out AMBAP: TModbusMBAP): TBytes;
var
  LLen: Word;
begin
  if Length(AFrame) < 8 then
    raise EModbusFrameError.Create('TCP frame too short');
  AMBAP.TransactionID := (AFrame[0] shl 8) or AFrame[1];
  AMBAP.ProtocolID    := (AFrame[2] shl 8) or AFrame[3];
  LLen                := (AFrame[4] shl 8) or AFrame[5];
  AMBAP.UnitID        := AFrame[6];
  if AMBAP.ProtocolID <> 0 then
    raise EModbusFrameError.CreateFmt('Invalid protocol ID: %d', [AMBAP.ProtocolID]);
  AMBAP.Length := LLen;
  // PDU starts at byte 7
  SetLength(Result, LLen - 1);
  if LLen > 1 then
    Move(AFrame[7], Result[0], LLen - 1);
end;

class function TModbusCodec.WrapRTU(AUnitID: Byte;
                                     const APDU: TBytes): TBytes;
var
  LCrc:   Word;
  LFrame: TBytes;
begin
  SetLength(LFrame, 1 + Length(APDU));
  LFrame[0] := AUnitID;
  if Length(APDU) > 0 then
    Move(APDU[0], LFrame[1], Length(APDU));
  LCrc := CRC16(LFrame);
  SetLength(Result, Length(LFrame) + 2);
  Move(LFrame[0], Result[0], Length(LFrame));
  Result[Length(LFrame)]     := Lo(LCrc); // CRC low byte first
  Result[Length(LFrame) + 1] := Hi(LCrc);
end;

class function TModbusCodec.UnwrapRTU(const AFrame: TBytes;
                                       out AUnitID: Byte): TBytes;
var
  LCrcCalc:     Word;
  LCrcReceived: Word;
  LDataLen:     Integer;
begin
  if Length(AFrame) < 4 then
    raise EModbusFrameError.Create('RTU frame too short');
  LDataLen := Length(AFrame) - 2;
  // Validate CRC
  LCrcCalc     := CRC16(Copy(AFrame, 0, LDataLen));
  LCrcReceived := AFrame[LDataLen] or (AFrame[LDataLen + 1] shl 8);
  if LCrcCalc <> LCrcReceived then
    raise EModbusFrameError.CreateFmt('RTU CRC error: expected %04X got %04X',
                                      [LCrcCalc, LCrcReceived]);
  AUnitID := AFrame[0];
  SetLength(Result, LDataLen - 1);
  if LDataLen > 1 then
    Move(AFrame[1], Result[0], LDataLen - 1);
end;

class function TModbusCodec.ParseResponse(const APDU: TBytes;
                                           AExpectedFC: Byte): TModbusResponse;
var
  LByteCount: Integer;
  I:          Integer;
begin
  if Length(APDU) < 2 then
    raise EModbusFrameError.Create('PDU too short');

  Result.FunctionCode  := APDU[0];
  Result.IsException   := (APDU[0] and $80) <> 0;
  Result.ExceptionCode := 0;
  Result.Coils         := nil;
  Result.Registers     := nil;

  if Result.IsException then
  begin
    Result.ExceptionCode := APDU[1];
    raise EModbusException.Create(TModbusExceptionCode(APDU[1]));
  end;

  if Result.FunctionCode <> AExpectedFC then
    raise EModbusFrameError.CreateFmt('Unexpected function code %02X (expected %02X)',
                                      [Result.FunctionCode, AExpectedFC]);

  LByteCount := APDU[1];

  case TModbusFunctionCode(Result.FunctionCode) of
    mfcReadCoils, mfcReadDiscreteInputs:
      begin
        SetLength(Result.Coils, LByteCount * 8);
        for I := 0 to LByteCount - 1 do
        begin
          var LByte := APDU[2 + I];
          var J: Integer;
          for J := 0 to 7 do
            Result.Coils[I * 8 + J] := (LByte and (1 shl J)) <> 0;
        end;
      end;
    mfcReadHoldingRegisters, mfcReadInputRegisters:
      begin
        SetLength(Result.Registers, LByteCount div 2);
        for I := 0 to High(Result.Registers) do
          Result.Registers[I] := (APDU[2 + I * 2] shl 8) or APDU[3 + I * 2];
      end;
    mfcWriteSingleCoil, mfcWriteSingleRegister,
    mfcWriteMultipleCoils, mfcWriteMultipleRegisters:
      ; // echo response, no data to parse
  end;
end;

end.
