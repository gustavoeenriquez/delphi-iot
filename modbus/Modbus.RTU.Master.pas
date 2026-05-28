unit Modbus.RTU.Master;

{
  Modbus RTU Master over serial port (COM / UART).

  Uses Windows CreateFile / ReadFile / WriteFile directly to avoid
  dependencies on third-party serial libraries. The same API works on
  any COM port (RS-232, RS-485 via USB adapter, virtual COM).

  Inter-frame silence: Modbus RTU requires 3.5 character times of
  silence between frames. At 9600 baud that is ~4 ms. We enforce
  this by waiting FInterFrameMs (default 5 ms) after each exchange.

  Usage:
    Master := TModbusRTUMaster.Create;
    Master.Open('COM3', 9600);
    Registers := Master.ReadHoldingRegisters(1, 0, 10);
    Master.WriteSingleRegister(1, 5, 1234);
    Master.Close;
    Master.Free;
}

interface

uses
  System.SysUtils,
  System.SyncObjs,
  Winapi.Windows,
  Modbus.Types,
  Modbus.Codec;

type
  TModbusRTUMaster = class
  private
    FHandle:         THandle;
    FLock:           TCriticalSection;
    FTimeout:        Integer;   // ms, read timeout
    FInterFrameMs:   Integer;   // silence between frames
    FOpen:           Boolean;

    procedure WriteBytes(const AData: TBytes);
    function  ReadBytes(ACount: Integer): TBytes;
    function  Exchange(AUnitID: Byte; const APDU: TBytes): TModbusResponse;
  public
    constructor Create;
    destructor  Destroy; override;

    procedure Open(const APort: string; ABaudRate: Integer = 9600;
                   ADataBits: Integer = 8; AParity: Char = 'N';
                   AStopBits: Integer = 1);
    procedure Close;
    function  IsOpen: Boolean;

    // ── Read operations ───────────────────────────────────────────────────
    function ReadCoils(AUnitID: Byte; AAddress, ACount: Word): TModbusCoils;
    function ReadDiscreteInputs(AUnitID: Byte; AAddress, ACount: Word): TModbusCoils;
    function ReadHoldingRegisters(AUnitID: Byte; AAddress, ACount: Word): TModbusRegisters;
    function ReadInputRegisters(AUnitID: Byte; AAddress, ACount: Word): TModbusRegisters;

    // ── Write operations ──────────────────────────────────────────────────
    procedure WriteSingleCoil(AUnitID: Byte; AAddress: Word; AValue: Boolean);
    procedure WriteSingleRegister(AUnitID: Byte; AAddress, AValue: Word);
    procedure WriteMultipleCoils(AUnitID: Byte; AAddress: Word;
                                  const AValues: TModbusCoils);
    procedure WriteMultipleRegisters(AUnitID: Byte; AAddress: Word;
                                      const AValues: TModbusRegisters);

    property Timeout:       Integer read FTimeout      write FTimeout;      // default 1000 ms
    property InterFrameMs:  Integer read FInterFrameMs write FInterFrameMs; // default 5 ms
  end;

implementation

uses
  System.Math;

{ TModbusRTUMaster }

constructor TModbusRTUMaster.Create;
begin
  inherited;
  FHandle       := INVALID_HANDLE_VALUE;
  FLock         := TCriticalSection.Create;
  FTimeout      := 1000;
  FInterFrameMs := 5;
  FOpen         := False;
end;

destructor TModbusRTUMaster.Destroy;
begin
  Close;
  FLock.Free;
  inherited;
end;

procedure TModbusRTUMaster.Open(const APort: string; ABaudRate: Integer;
                                 ADataBits: Integer; AParity: Char;
                                 AStopBits: Integer);
var
  LPortName: string;
  LDCB:      TDCB;
  LTO:       TCommTimeouts;
begin
  FLock.Enter;
  try
    if FOpen then
      Close;

    // Prepend \\.\  so COM10+ work correctly
    if APort.StartsWith('\\') then
      LPortName := APort
    else
      LPortName := '\\.\' + APort;

    FHandle := CreateFile(PChar(LPortName),
                          GENERIC_READ or GENERIC_WRITE,
                          0, nil, OPEN_EXISTING,
                          FILE_ATTRIBUTE_NORMAL, 0);
    if FHandle = INVALID_HANDLE_VALUE then
      raise EModbusError.CreateFmt('Cannot open %s: %s',
              [APort, SysErrorMessage(GetLastError)]);

    // Get current DCB then overwrite only what we need
    if not GetCommState(FHandle, LDCB) then
    begin
      CloseHandle(FHandle);
      FHandle := INVALID_HANDLE_VALUE;
      raise EModbusError.CreateFmt('GetCommState failed on %s: %s',
              [APort, SysErrorMessage(GetLastError)]);
    end;

    LDCB.DCBlength := SizeOf(TDCB);
    LDCB.BaudRate  := ABaudRate;
    LDCB.ByteSize  := ADataBits;
    // Flags DWORD: bit0=fBinary(always 1), bit1=fParity, rest=0 (no flow control)
    LDCB.Flags := 1;                          // fBinary = 1
    if AParity <> 'N' then
      LDCB.Flags := LDCB.Flags or 2;         // fParity = 1
    case AStopBits of
      2: LDCB.StopBits := TWOSTOPBITS;
    else LDCB.StopBits := ONESTOPBIT;
    end;
    case AParity of
      'E': LDCB.Parity := EVENPARITY;
      'O': LDCB.Parity := ODDPARITY;
    else   LDCB.Parity := NOPARITY;
    end;

    if not SetCommState(FHandle, LDCB) then
    begin
      CloseHandle(FHandle);
      FHandle := INVALID_HANDLE_VALUE;
      raise EModbusError.CreateFmt('SetCommState failed on %s: %s',
              [APort, SysErrorMessage(GetLastError)]);
    end;

    // Timeouts: total read timeout = FTimeout ms
    LTO.ReadIntervalTimeout         := 50;           // max ms between bytes
    LTO.ReadTotalTimeoutMultiplier  := 0;
    LTO.ReadTotalTimeoutConstant    := FTimeout;
    LTO.WriteTotalTimeoutMultiplier := 0;
    LTO.WriteTotalTimeoutConstant   := FTimeout;
    SetCommTimeouts(FHandle, LTO);

    PurgeComm(FHandle, PURGE_RXCLEAR or PURGE_TXCLEAR);
    FOpen := True;
  finally
    FLock.Leave;
  end;
end;

procedure TModbusRTUMaster.Close;
begin
  FLock.Enter;
  try
    if FHandle <> INVALID_HANDLE_VALUE then
    begin
      CloseHandle(FHandle);
      FHandle := INVALID_HANDLE_VALUE;
    end;
    FOpen := False;
  finally
    FLock.Leave;
  end;
end;

function TModbusRTUMaster.IsOpen: Boolean;
begin
  Result := FOpen;
end;

procedure TModbusRTUMaster.WriteBytes(const AData: TBytes);
var
  LWritten: DWORD;
begin
  if not WriteFile(FHandle, AData[0], Length(AData), LWritten, nil) then
    raise EModbusError.CreateFmt('Serial write failed: %s',
            [SysErrorMessage(GetLastError)]);
  if LWritten <> DWORD(Length(AData)) then
    raise EModbusError.Create('Serial write: incomplete');
end;

function TModbusRTUMaster.ReadBytes(ACount: Integer): TBytes;
var
  LRead:   DWORD;
  LTotal:  Integer;
  LBuf:    TBytes;
begin
  SetLength(Result, 0);
  SetLength(LBuf, ACount);
  LTotal := 0;
  while LTotal < ACount do
  begin
    if not ReadFile(FHandle, LBuf[LTotal], ACount - LTotal, LRead, nil) then
      raise EModbusFrameError.CreateFmt('Serial read failed: %s',
              [SysErrorMessage(GetLastError)]);
    if LRead = 0 then
      raise EModbusTimeout.Create('Modbus RTU timeout');
    Inc(LTotal, LRead);
  end;
  SetLength(Result, LTotal);
  Move(LBuf[0], Result[0], LTotal);
end;

function TModbusRTUMaster.Exchange(AUnitID: Byte;
                                    const APDU: TBytes): TModbusResponse;
var
  LFrame:       TBytes;
  LRespHeader:  TBytes;
  LFC:          Byte;
  LExpectedLen: Integer;
  LRespData:    TBytes;
  LFullResp:    TBytes;
  LUnitID:      Byte;
begin
  FLock.Enter;
  try
    LFrame := TModbusCodec.WrapRTU(AUnitID, APDU);
    PurgeComm(FHandle, PURGE_RXCLEAR);
    WriteBytes(LFrame);

    // Read first 2 bytes: UnitID + FC (or exception FC)
    LRespHeader := ReadBytes(2);
    LFC := LRespHeader[1];

    // Determine remaining bytes based on FC
    // All counts = bytes AFTER the 2 already-read (UnitID + FC)
    if (LFC and $80) <> 0 then
      LExpectedLen := 3  // ExceptionCode(1) + CRC(2)
    else
      case TModbusFunctionCode(LFC) of
        mfcReadCoils, mfcReadDiscreteInputs,
        mfcReadHoldingRegisters, mfcReadInputRegisters:
        begin
          // Read byte-count byte, then data + CRC(2)
          LRespData    := ReadBytes(1);
          LExpectedLen := LRespData[0] + 2;
          SetLength(LFullResp, 3 + LExpectedLen);
          LFullResp[0] := LRespHeader[0];
          LFullResp[1] := LRespHeader[1];
          LFullResp[2] := LRespData[0];
          LRespData    := ReadBytes(LExpectedLen);
          Move(LRespData[0], LFullResp[3], LExpectedLen);
          Sleep(FInterFrameMs);
          Result := TModbusCodec.ParseResponse(
                      TModbusCodec.UnwrapRTU(LFullResp, LUnitID), APDU[0]);
          Exit;
        end;
        // Echo response: Addr(2) + Value/Count(2) + CRC(2) = 6 bytes after header
        mfcWriteSingleCoil, mfcWriteSingleRegister,
        mfcWriteMultipleCoils, mfcWriteMultipleRegisters:
          LExpectedLen := 6;
      else
        LExpectedLen := 2;
      end;

    // Read remaining bytes
    LRespData := ReadBytes(LExpectedLen);
    SetLength(LFullResp, 2 + LExpectedLen);
    Move(LRespHeader[0], LFullResp[0], 2);
    Move(LRespData[0], LFullResp[2], LExpectedLen);

    Sleep(FInterFrameMs);
    Result := TModbusCodec.ParseResponse(
                TModbusCodec.UnwrapRTU(LFullResp, LUnitID), APDU[0]);
  finally
    FLock.Leave;
  end;
end;

// ── Read operations ──────────────────────────────────────────────────────────

function TModbusRTUMaster.ReadCoils(AUnitID: Byte;
                                     AAddress, ACount: Word): TModbusCoils;
var
  LResp: TModbusResponse;
begin
  LResp := Exchange(AUnitID,
    TModbusCodec.BuildReadRequest(Byte(mfcReadCoils), AAddress, ACount));
  SetLength(LResp.Coils, ACount);
  Result := LResp.Coils;
end;

function TModbusRTUMaster.ReadDiscreteInputs(AUnitID: Byte;
                                               AAddress, ACount: Word): TModbusCoils;
var
  LResp: TModbusResponse;
begin
  LResp := Exchange(AUnitID,
    TModbusCodec.BuildReadRequest(Byte(mfcReadDiscreteInputs), AAddress, ACount));
  SetLength(LResp.Coils, ACount);
  Result := LResp.Coils;
end;

function TModbusRTUMaster.ReadHoldingRegisters(AUnitID: Byte;
                                                AAddress, ACount: Word): TModbusRegisters;
begin
  Result := Exchange(AUnitID,
    TModbusCodec.BuildReadRequest(Byte(mfcReadHoldingRegisters), AAddress, ACount)).Registers;
end;

function TModbusRTUMaster.ReadInputRegisters(AUnitID: Byte;
                                               AAddress, ACount: Word): TModbusRegisters;
begin
  Result := Exchange(AUnitID,
    TModbusCodec.BuildReadRequest(Byte(mfcReadInputRegisters), AAddress, ACount)).Registers;
end;

// ── Write operations ─────────────────────────────────────────────────────────

procedure TModbusRTUMaster.WriteSingleCoil(AUnitID: Byte;
                                            AAddress: Word; AValue: Boolean);
begin
  Exchange(AUnitID, TModbusCodec.BuildWriteSingleCoil(AAddress, AValue));
end;

procedure TModbusRTUMaster.WriteSingleRegister(AUnitID: Byte;
                                                AAddress, AValue: Word);
begin
  Exchange(AUnitID, TModbusCodec.BuildWriteSingleRegister(AAddress, AValue));
end;

procedure TModbusRTUMaster.WriteMultipleCoils(AUnitID: Byte; AAddress: Word;
                                               const AValues: TModbusCoils);
begin
  Exchange(AUnitID, TModbusCodec.BuildWriteMultipleCoils(AAddress, AValues));
end;

procedure TModbusRTUMaster.WriteMultipleRegisters(AUnitID: Byte; AAddress: Word;
                                                   const AValues: TModbusRegisters);
begin
  Exchange(AUnitID, TModbusCodec.BuildWriteMultipleRegisters(AAddress, AValues));
end;

end.
