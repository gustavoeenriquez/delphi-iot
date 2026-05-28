unit Modbus.Types;

interface

uses
  System.SysUtils;

type
  // ── Function codes ──────────────────────────────────────────────────────────
  TModbusFunctionCode = (
    mfcReadCoils              = $01,
    mfcReadDiscreteInputs     = $02,
    mfcReadHoldingRegisters   = $03,
    mfcReadInputRegisters     = $04,
    mfcWriteSingleCoil        = $05,
    mfcWriteSingleRegister    = $06,
    mfcWriteMultipleCoils     = $0F,
    mfcWriteMultipleRegisters = $10
  );

  // ── Exception codes (returned by slave when FC | $80) ──────────────────────
  TModbusExceptionCode = (
    mecIllegalFunction           = $01,
    mecIllegalDataAddress        = $02,
    mecIllegalDataValue          = $03,
    mecServerDeviceFailure       = $04,
    mecAcknowledge               = $05,
    mecServerDeviceBusy          = $06,
    mecMemoryParityError         = $08,
    mecGatewayPathUnavailable    = $0A,
    mecGatewayTargetDeviceFailed = $0B
  );

  // ── Data types ───────────────────────────────────────────────────────────────
  TModbusCoils     = TArray<Boolean>;
  TModbusRegisters = TArray<Word>;

  // ── Parsed response ──────────────────────────────────────────────────────────
  TModbusResponse = record
    FunctionCode:  Byte;
    IsException:   Boolean;
    ExceptionCode: Byte;
    Coils:         TModbusCoils;
    Registers:     TModbusRegisters;
  end;

  // ── Exceptions ───────────────────────────────────────────────────────────────
  EModbusError = class(Exception);

  EModbusException = class(EModbusError)
  private
    FCode: TModbusExceptionCode;
  public
    constructor Create(ACode: TModbusExceptionCode);
    property Code: TModbusExceptionCode read FCode;
  end;

  EModbusTimeout    = class(EModbusError);
  EModbusFrameError = class(EModbusError);

// ── Helpers ──────────────────────────────────────────────────────────────────
function ModbusExceptionMessage(ACode: TModbusExceptionCode): string;

implementation

{ EModbusException }

constructor EModbusException.Create(ACode: TModbusExceptionCode);
begin
  FCode := ACode;
  inherited CreateFmt('Modbus exception %d: %s', [Ord(ACode), ModbusExceptionMessage(ACode)]);
end;

function ModbusExceptionMessage(ACode: TModbusExceptionCode): string;
begin
  case ACode of
    mecIllegalFunction:           Result := 'Illegal Function';
    mecIllegalDataAddress:        Result := 'Illegal Data Address';
    mecIllegalDataValue:          Result := 'Illegal Data Value';
    mecServerDeviceFailure:       Result := 'Server Device Failure';
    mecAcknowledge:               Result := 'Acknowledge';
    mecServerDeviceBusy:          Result := 'Server Device Busy';
    mecMemoryParityError:         Result := 'Memory Parity Error';
    mecGatewayPathUnavailable:    Result := 'Gateway Path Unavailable';
    mecGatewayTargetDeviceFailed: Result := 'Gateway Target Device Failed';
  else
    Result := 'Unknown Exception';
  end;
end;

end.
