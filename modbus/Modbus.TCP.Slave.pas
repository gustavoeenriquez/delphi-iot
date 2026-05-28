unit Modbus.TCP.Slave;

{
  Modbus TCP Slave (server side).

  Maintains an internal data model:
    Coils            — boolean read/write (FC 01, 05, 0F)
    Discrete Inputs  — boolean read-only  (FC 02)
    Holding Regs     — word read/write    (FC 03, 06, 10)
    Input Regs       — word read-only     (FC 04)

  Each table is pre-allocated to MaxAddress entries (default 65536).
  Reads/Writes outside [0..MaxAddress-1] return exception 02 (Illegal Data Address).

  Callbacks let the host application react to incoming requests:
    OnCoilWrite       — fired after WriteSingleCoil / WriteMultipleCoils
    OnRegisterWrite   — fired after WriteSingleRegister / WriteMultipleRegisters
    OnReadCoils       — optional pre-read hook (set coil values before response)
    OnReadRegisters   — optional pre-read hook

  Thread safety: internal data model is protected by a single lock.
  Indy's TIdTCPServer calls request handlers from a thread pool — the lock
  prevents concurrent access to the data tables.
}

interface

uses
  System.SysUtils,
  System.SyncObjs,
  System.Classes,
  IdTCPServer,
  IdContext,
  IdGlobal,
  Modbus.Types,
  Modbus.Codec;

type
  TModbusCoilWriteEvent    = procedure(Sender: TObject; AUnitID: Byte;
                                        AAddress: Word; AValue: Boolean) of object;
  TModbusRegWriteEvent     = procedure(Sender: TObject; AUnitID: Byte;
                                        AAddress, AValue: Word) of object;
  TModbusCoilReadEvent     = procedure(Sender: TObject; AUnitID: Byte;
                                        AAddress, ACount: Word) of object;
  TModbusRegReadEvent      = procedure(Sender: TObject; AUnitID: Byte;
                                        AAddress, ACount: Word) of object;

  TModbusTCPSlave = class
  private
    FServer:           TIdTCPServer;
    FLock:             TCriticalSection;
    FCoils:            TModbusCoils;
    FDiscreteInputs:   TModbusCoils;
    FHoldingRegisters: TModbusRegisters;
    FInputRegisters:   TModbusRegisters;
    FMaxAddress:       Integer;

    FOnCoilWrite:    TModbusCoilWriteEvent;
    FOnRegWrite:     TModbusRegWriteEvent;
    FOnReadCoils:    TModbusCoilReadEvent;
    FOnReadRegs:     TModbusRegReadEvent;

    procedure ServerExecute(AContext: TIdContext);
    function  HandleRequest(AUnitID: Byte; const APDU: TBytes): TBytes;
    function  ExceptionPDU(AFunctionCode, AExceptionCode: Byte): TBytes;
    function  CheckRange(AAddress, ACount: Word; ATableSize: Integer): Boolean;
  public
    constructor Create(AMaxAddress: Integer = 65536);
    destructor  Destroy; override;

    procedure Start(APort: Integer = 502);
    procedure Stop;
    function  Active: Boolean;

    // ── Data model accessors (thread-safe) ────────────────────────────────
    procedure SetCoil(AAddress: Word; AValue: Boolean);
    function  GetCoil(AAddress: Word): Boolean;
    procedure SetDiscreteInput(AAddress: Word; AValue: Boolean);
    function  GetDiscreteInput(AAddress: Word): Boolean;
    procedure SetHoldingRegister(AAddress: Word; AValue: Word);
    function  GetHoldingRegister(AAddress: Word): Word;
    procedure SetInputRegister(AAddress: Word; AValue: Word);
    function  GetInputRegister(AAddress: Word): Word;

    property OnCoilWrite:    TModbusCoilWriteEvent read FOnCoilWrite  write FOnCoilWrite;
    property OnRegWrite:     TModbusRegWriteEvent  read FOnRegWrite   write FOnRegWrite;
    property OnReadCoils:    TModbusCoilReadEvent  read FOnReadCoils  write FOnReadCoils;
    property OnReadRegs:     TModbusRegReadEvent   read FOnReadRegs   write FOnReadRegs;
  end;

implementation

{ TModbusTCPSlave }

constructor TModbusTCPSlave.Create(AMaxAddress: Integer);
begin
  inherited Create;
  FMaxAddress := AMaxAddress;
  SetLength(FCoils,            AMaxAddress);
  SetLength(FDiscreteInputs,   AMaxAddress);
  SetLength(FHoldingRegisters, AMaxAddress);
  SetLength(FInputRegisters,   AMaxAddress);
  FLock   := TCriticalSection.Create;
  FServer := TIdTCPServer.Create(nil);
  FServer.OnExecute := ServerExecute;
end;

destructor TModbusTCPSlave.Destroy;
begin
  Stop;
  FServer.Free;
  FLock.Free;
  inherited;
end;

procedure TModbusTCPSlave.Start(APort: Integer);
begin
  FServer.DefaultPort := APort;
  FServer.Active      := True;
end;

procedure TModbusTCPSlave.Stop;
begin
  if FServer.Active then
    FServer.Active := False;
end;

function TModbusTCPSlave.Active: Boolean;
begin
  Result := FServer.Active;
end;

// ── Data model accessors ─────────────────────────────────────────────────────

procedure TModbusTCPSlave.SetCoil(AAddress: Word; AValue: Boolean);
begin
  FLock.Enter;
  try
    FCoils[AAddress] := AValue;
  finally
    FLock.Leave;
  end;
end;

function TModbusTCPSlave.GetCoil(AAddress: Word): Boolean;
begin
  FLock.Enter;
  try
    Result := FCoils[AAddress];
  finally
    FLock.Leave;
  end;
end;

procedure TModbusTCPSlave.SetDiscreteInput(AAddress: Word; AValue: Boolean);
begin
  FLock.Enter;
  try
    FDiscreteInputs[AAddress] := AValue;
  finally
    FLock.Leave;
  end;
end;

function TModbusTCPSlave.GetDiscreteInput(AAddress: Word): Boolean;
begin
  FLock.Enter;
  try
    Result := FDiscreteInputs[AAddress];
  finally
    FLock.Leave;
  end;
end;

procedure TModbusTCPSlave.SetHoldingRegister(AAddress: Word; AValue: Word);
begin
  FLock.Enter;
  try
    FHoldingRegisters[AAddress] := AValue;
  finally
    FLock.Leave;
  end;
end;

function TModbusTCPSlave.GetHoldingRegister(AAddress: Word): Word;
begin
  FLock.Enter;
  try
    Result := FHoldingRegisters[AAddress];
  finally
    FLock.Leave;
  end;
end;

procedure TModbusTCPSlave.SetInputRegister(AAddress: Word; AValue: Word);
begin
  FLock.Enter;
  try
    FInputRegisters[AAddress] := AValue;
  finally
    FLock.Leave;
  end;
end;

function TModbusTCPSlave.GetInputRegister(AAddress: Word): Word;
begin
  FLock.Enter;
  try
    Result := FInputRegisters[AAddress];
  finally
    FLock.Leave;
  end;
end;

// ── Internal helpers ─────────────────────────────────────────────────────────

function TModbusTCPSlave.ExceptionPDU(AFunctionCode, AExceptionCode: Byte): TBytes;
begin
  SetLength(Result, 2);
  Result[0] := AFunctionCode or $80;
  Result[1] := AExceptionCode;
end;

function TModbusTCPSlave.CheckRange(AAddress, ACount: Word; ATableSize: Integer): Boolean;
begin
  Result := (Integer(AAddress) + Integer(ACount)) <= ATableSize;
end;

// ── Request handler (called from Indy thread pool) ───────────────────────────

function TModbusTCPSlave.HandleRequest(AUnitID: Byte; const APDU: TBytes): TBytes;
var
  LFC:       Byte;
  LAddress:  Word;
  LCount:    Word;
  LValue:    Word;
  LByteCount: Integer;
  I:         Integer;
  LByte:     Byte;
  LBitIdx:   Integer;
begin
  if Length(APDU) < 1 then
  begin
    Result := ExceptionPDU(0, Byte(mecIllegalFunction));
    Exit;
  end;

  LFC := APDU[0];

  case TModbusFunctionCode(LFC) of

    // ── FC 01: Read Coils ────────────────────────────────────────────────
    mfcReadCoils:
    begin
      if Length(APDU) < 5 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress := (APDU[1] shl 8) or APDU[2];
      LCount   := (APDU[3] shl 8) or APDU[4];
      if not CheckRange(LAddress, LCount, FMaxAddress) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      if Assigned(FOnReadCoils) then FOnReadCoils(Self, AUnitID, LAddress, LCount);
      LByteCount := (LCount + 7) div 8;
      SetLength(Result, 2 + LByteCount);
      Result[0] := LFC;
      Result[1] := LByteCount;
      FLock.Enter;
      try
        for I := 0 to LCount - 1 do
        begin
          LBitIdx := I mod 8;
          if FCoils[LAddress + I] then
            Result[2 + I div 8] := Result[2 + I div 8] or (1 shl LBitIdx);
        end;
      finally
        FLock.Leave;
      end;
    end;

    // ── FC 02: Read Discrete Inputs ──────────────────────────────────────
    mfcReadDiscreteInputs:
    begin
      if Length(APDU) < 5 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress := (APDU[1] shl 8) or APDU[2];
      LCount   := (APDU[3] shl 8) or APDU[4];
      if not CheckRange(LAddress, LCount, FMaxAddress) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      if Assigned(FOnReadCoils) then FOnReadCoils(Self, AUnitID, LAddress, LCount);
      LByteCount := (LCount + 7) div 8;
      SetLength(Result, 2 + LByteCount);
      Result[0] := LFC;
      Result[1] := LByteCount;
      FLock.Enter;
      try
        for I := 0 to LCount - 1 do
        begin
          LBitIdx := I mod 8;
          if FDiscreteInputs[LAddress + I] then
            Result[2 + I div 8] := Result[2 + I div 8] or (1 shl LBitIdx);
        end;
      finally
        FLock.Leave;
      end;
    end;

    // ── FC 03: Read Holding Registers ────────────────────────────────────
    mfcReadHoldingRegisters:
    begin
      if Length(APDU) < 5 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress := (APDU[1] shl 8) or APDU[2];
      LCount   := (APDU[3] shl 8) or APDU[4];
      if not CheckRange(LAddress, LCount, FMaxAddress) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      if Assigned(FOnReadRegs) then FOnReadRegs(Self, AUnitID, LAddress, LCount);
      LByteCount := LCount * 2;
      SetLength(Result, 2 + LByteCount);
      Result[0] := LFC;
      Result[1] := LByteCount;
      FLock.Enter;
      try
        for I := 0 to LCount - 1 do
        begin
          Result[2 + I * 2]     := Hi(FHoldingRegisters[LAddress + I]);
          Result[2 + I * 2 + 1] := Lo(FHoldingRegisters[LAddress + I]);
        end;
      finally
        FLock.Leave;
      end;
    end;

    // ── FC 04: Read Input Registers ──────────────────────────────────────
    mfcReadInputRegisters:
    begin
      if Length(APDU) < 5 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress := (APDU[1] shl 8) or APDU[2];
      LCount   := (APDU[3] shl 8) or APDU[4];
      if not CheckRange(LAddress, LCount, FMaxAddress) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      if Assigned(FOnReadRegs) then FOnReadRegs(Self, AUnitID, LAddress, LCount);
      LByteCount := LCount * 2;
      SetLength(Result, 2 + LByteCount);
      Result[0] := LFC;
      Result[1] := LByteCount;
      FLock.Enter;
      try
        for I := 0 to LCount - 1 do
        begin
          Result[2 + I * 2]     := Hi(FInputRegisters[LAddress + I]);
          Result[2 + I * 2 + 1] := Lo(FInputRegisters[LAddress + I]);
        end;
      finally
        FLock.Leave;
      end;
    end;

    // ── FC 05: Write Single Coil ─────────────────────────────────────────
    mfcWriteSingleCoil:
    begin
      if Length(APDU) < 5 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress := (APDU[1] shl 8) or APDU[2];
      LValue   := (APDU[3] shl 8) or APDU[4];
      if Integer(LAddress) >= FMaxAddress then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      if (LValue <> $FF00) and (LValue <> $0000) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      FLock.Enter;
      try
        FCoils[LAddress] := (LValue = $FF00);
      finally
        FLock.Leave;
      end;
      if Assigned(FOnCoilWrite) then FOnCoilWrite(Self, AUnitID, LAddress, LValue = $FF00);
      // Echo request
      SetLength(Result, 5);
      Move(APDU[0], Result[0], 5);
    end;

    // ── FC 06: Write Single Register ─────────────────────────────────────
    mfcWriteSingleRegister:
    begin
      if Length(APDU) < 5 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress := (APDU[1] shl 8) or APDU[2];
      LValue   := (APDU[3] shl 8) or APDU[4];
      if Integer(LAddress) >= FMaxAddress then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      FLock.Enter;
      try
        FHoldingRegisters[LAddress] := LValue;
      finally
        FLock.Leave;
      end;
      if Assigned(FOnRegWrite) then FOnRegWrite(Self, AUnitID, LAddress, LValue);
      SetLength(Result, 5);
      Move(APDU[0], Result[0], 5);
    end;

    // ── FC 0F: Write Multiple Coils ──────────────────────────────────────
    mfcWriteMultipleCoils:
    begin
      if Length(APDU) < 6 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress   := (APDU[1] shl 8) or APDU[2];
      LCount     := (APDU[3] shl 8) or APDU[4];
      LByteCount := APDU[5];
      if (Length(APDU) < 6 + LByteCount) then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      if not CheckRange(LAddress, LCount, FMaxAddress) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      FLock.Enter;
      try
        for I := 0 to LCount - 1 do
        begin
          LByte   := APDU[6 + I div 8];
          LBitIdx := I mod 8;
          FCoils[LAddress + I] := (LByte and (1 shl LBitIdx)) <> 0;
          if Assigned(FOnCoilWrite) then
            FOnCoilWrite(Self, AUnitID, LAddress + I, FCoils[LAddress + I]);
        end;
      finally
        FLock.Leave;
      end;
      // Echo: FC + Start + Count
      SetLength(Result, 5);
      Result[0] := LFC;
      Result[1] := Hi(LAddress);
      Result[2] := Lo(LAddress);
      Result[3] := Hi(LCount);
      Result[4] := Lo(LCount);
    end;

    // ── FC 10: Write Multiple Registers ─────────────────────────────────
    mfcWriteMultipleRegisters:
    begin
      if Length(APDU) < 6 then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      LAddress   := (APDU[1] shl 8) or APDU[2];
      LCount     := (APDU[3] shl 8) or APDU[4];
      LByteCount := APDU[5];
      if (Length(APDU) < 6 + LByteCount) then begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataValue)); Exit; end;
      if not CheckRange(LAddress, LCount, FMaxAddress) then
      begin Result := ExceptionPDU(LFC, Byte(mecIllegalDataAddress)); Exit; end;
      FLock.Enter;
      try
        for I := 0 to LCount - 1 do
        begin
          LValue := (APDU[6 + I * 2] shl 8) or APDU[7 + I * 2];
          FHoldingRegisters[LAddress + I] := LValue;
          if Assigned(FOnRegWrite) then
            FOnRegWrite(Self, AUnitID, LAddress + I, LValue);
        end;
      finally
        FLock.Leave;
      end;
      SetLength(Result, 5);
      Result[0] := LFC;
      Result[1] := Hi(LAddress);
      Result[2] := Lo(LAddress);
      Result[3] := Hi(LCount);
      Result[4] := Lo(LCount);
    end;

  else
    Result := ExceptionPDU(LFC, Byte(mecIllegalFunction));
  end;
end;

procedure TModbusTCPSlave.ServerExecute(AContext: TIdContext);
var
  LRawReq:   TIdBytes;
  LReqBytes: TBytes;
  LMBAP:     TModbusMBAP;
  LReqPDU:   TBytes;
  LRespPDU:  TBytes;
  LResponse: TBytes;
  LLen:      Word;
begin
  try
    // Read MBAP header; AAppend=False → Indy sizes the buffer
    AContext.Connection.IOHandler.ReadBytes(LRawReq, 7, False);

    // Length field = UnitID (1) + PDU (n)
    LLen := (LRawReq[4] shl 8) or LRawReq[5];

    // Append remaining PDU bytes; AAppend=True → Indy extends the buffer
    if LLen > 1 then
      AContext.Connection.IOHandler.ReadBytes(LRawReq, LLen - 1, True);

    // Convert to TBytes
    SetLength(LReqBytes, Length(LRawReq));
    Move(LRawReq[0], LReqBytes[0], Length(LRawReq));

    // Unwrap TCP frame
    LReqPDU := TModbusCodec.UnwrapTCP(LReqBytes, LMBAP);

    // Process request
    LRespPDU := HandleRequest(LMBAP.UnitID, LReqPDU);

    // Wrap and send response
    LResponse := TModbusCodec.WrapTCP(LMBAP.TransactionID, LMBAP.UnitID, LRespPDU);
    AContext.Connection.IOHandler.Write(TIdBytes(LResponse));
  except
    // Drop the connection on any framing or transport error
    AContext.Connection.Disconnect;
  end;
end;

end.
