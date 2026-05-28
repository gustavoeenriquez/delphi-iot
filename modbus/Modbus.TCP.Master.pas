unit Modbus.TCP.Master;

{
  Modbus TCP Master (client side).

  Usage:
    Master := TModbusTCPMaster.Create;
    Master.Connect('192.168.1.10', 502);
    Registers := Master.ReadHoldingRegisters(UnitID, StartAddress, Count);
    Master.WriteSingleRegister(UnitID, Address, Value);
    Master.Disconnect;
    Master.Free;

  All methods are blocking and raise on error:
    EModbusException  — slave returned exception response
    EModbusTimeout    — no response within Timeout ms
    EModbusFrameError — malformed frame received
    EIdException      — TCP transport error (Indy)
}

interface

uses
  System.SysUtils,
  System.SyncObjs,
  IdTCPClient,
  IdGlobal,
  Modbus.Types,
  Modbus.Codec;

type
  TModbusTCPMaster = class
  private
    FClient:        TIdTCPClient;
    FLock:          TCriticalSection;
    FTimeout:       Integer;  // ms
    FTransactionID: Word;
    function  NextTransactionID: Word;
    function  SendAndReceive(AUnitID: Byte; const APDU: TBytes): TModbusResponse;
  public
    constructor Create;
    destructor  Destroy; override;

    procedure Connect(const AHost: string; APort: Integer = 502);
    procedure Disconnect;
    function  Connected: Boolean;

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

    property Timeout: Integer read FTimeout write FTimeout; // default 3000 ms
  end;

implementation

{ TModbusTCPMaster }

constructor TModbusTCPMaster.Create;
begin
  inherited;
  FClient         := TIdTCPClient.Create(nil);
  FLock           := TCriticalSection.Create;
  FTimeout        := 3000;
  FTransactionID  := 0;
end;

destructor TModbusTCPMaster.Destroy;
begin
  Disconnect;
  FClient.Free;
  FLock.Free;
  inherited;
end;

procedure TModbusTCPMaster.Connect(const AHost: string; APort: Integer);
begin
  FLock.Enter;
  try
    if FClient.Connected then
      FClient.Disconnect;
    FClient.Host              := AHost;
    FClient.Port              := APort;
    FClient.ConnectTimeout    := FTimeout;
    FClient.ReadTimeout       := FTimeout;
    FClient.Connect;
  finally
    FLock.Leave;
  end;
end;

procedure TModbusTCPMaster.Disconnect;
begin
  FLock.Enter;
  try
    if FClient.Connected then
      FClient.Disconnect;
  finally
    FLock.Leave;
  end;
end;

function TModbusTCPMaster.Connected: Boolean;
begin
  Result := FClient.Connected;
end;

function TModbusTCPMaster.NextTransactionID: Word;
begin
  Inc(FTransactionID);
  Result := FTransactionID;
end;

function TModbusTCPMaster.SendAndReceive(AUnitID: Byte;
                                          const APDU: TBytes): TModbusResponse;
var
  LTID:        Word;
  LRequest:    TBytes;
  LRespBuf:    TIdBytes;
  LRespBytes:  TBytes;
  LMBAP:       TModbusMBAP;
  LPDULen:     Integer;
begin
  FLock.Enter;
  try
    LTID     := NextTransactionID;
    LRequest := TModbusCodec.WrapTCP(LTID, AUnitID, APDU);

    // Send request
    FClient.IOHandler.Write(TIdBytes(LRequest));

    // Read MBAP header (7 bytes); AAppend=False → Indy sizes the buffer itself
    FClient.IOHandler.ReadBytes(LRespBuf, 7, False);

    // Length field = UnitID (1) + PDU (n)
    LPDULen := (LRespBuf[4] shl 8) or LRespBuf[5];

    // Append remaining PDU bytes; AAppend=True → Indy extends the buffer
    if LPDULen > 1 then
      FClient.IOHandler.ReadBytes(LRespBuf, LPDULen - 1, True);

    // Convert to TBytes for codec
    SetLength(LRespBytes, Length(LRespBuf));
    Move(LRespBuf[0], LRespBytes[0], Length(LRespBuf));

    // Unwrap and parse
    Result := TModbusCodec.ParseResponse(
                TModbusCodec.UnwrapTCP(LRespBytes, LMBAP),
                APDU[0]);
  finally
    FLock.Leave;
  end;
end;

// ── Read operations ─────────────────────────────────────────────────────────

function TModbusTCPMaster.ReadCoils(AUnitID: Byte;
                                     AAddress, ACount: Word): TModbusCoils;
var
  LPDU: TBytes;
  LResp: TModbusResponse;
begin
  LPDU  := TModbusCodec.BuildReadRequest(Byte(mfcReadCoils), AAddress, ACount);
  LResp := SendAndReceive(AUnitID, LPDU);
  // Trim to requested count (byte-packing may give up to 7 extra bits)
  SetLength(LResp.Coils, ACount);
  Result := LResp.Coils;
end;

function TModbusTCPMaster.ReadDiscreteInputs(AUnitID: Byte;
                                               AAddress, ACount: Word): TModbusCoils;
var
  LPDU: TBytes;
  LResp: TModbusResponse;
begin
  LPDU  := TModbusCodec.BuildReadRequest(Byte(mfcReadDiscreteInputs), AAddress, ACount);
  LResp := SendAndReceive(AUnitID, LPDU);
  SetLength(LResp.Coils, ACount);
  Result := LResp.Coils;
end;

function TModbusTCPMaster.ReadHoldingRegisters(AUnitID: Byte;
                                                AAddress, ACount: Word): TModbusRegisters;
var
  LPDU: TBytes;
  LResp: TModbusResponse;
begin
  LPDU   := TModbusCodec.BuildReadRequest(Byte(mfcReadHoldingRegisters), AAddress, ACount);
  LResp  := SendAndReceive(AUnitID, LPDU);
  Result := LResp.Registers;
end;

function TModbusTCPMaster.ReadInputRegisters(AUnitID: Byte;
                                               AAddress, ACount: Word): TModbusRegisters;
var
  LPDU: TBytes;
  LResp: TModbusResponse;
begin
  LPDU   := TModbusCodec.BuildReadRequest(Byte(mfcReadInputRegisters), AAddress, ACount);
  LResp  := SendAndReceive(AUnitID, LPDU);
  Result := LResp.Registers;
end;

// ── Write operations ─────────────────────────────────────────────────────────

procedure TModbusTCPMaster.WriteSingleCoil(AUnitID: Byte;
                                            AAddress: Word; AValue: Boolean);
begin
  SendAndReceive(AUnitID, TModbusCodec.BuildWriteSingleCoil(AAddress, AValue));
end;

procedure TModbusTCPMaster.WriteSingleRegister(AUnitID: Byte;
                                                AAddress, AValue: Word);
begin
  SendAndReceive(AUnitID, TModbusCodec.BuildWriteSingleRegister(AAddress, AValue));
end;

procedure TModbusTCPMaster.WriteMultipleCoils(AUnitID: Byte; AAddress: Word;
                                               const AValues: TModbusCoils);
begin
  SendAndReceive(AUnitID, TModbusCodec.BuildWriteMultipleCoils(AAddress, AValues));
end;

procedure TModbusTCPMaster.WriteMultipleRegisters(AUnitID: Byte; AAddress: Word;
                                                   const AValues: TModbusRegisters);
begin
  SendAndReceive(AUnitID, TModbusCodec.BuildWriteMultipleRegisters(AAddress, AValues));
end;

end.
