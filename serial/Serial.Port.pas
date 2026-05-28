unit Serial.Port;

{
  Synchronous Windows serial port (CreateFile / ReadFile / WriteFile).
  No third-party dependencies.

  Read(ACount, ATimeoutMs)
    Blocks until exactly ACount bytes are received or the total timeout expires.
    Raises ESerialTimeout on timeout.

  ReadAvailable(ATimeoutMs)
    Returns whatever bytes arrive within ATimeoutMs (can be fewer than
    the requested buffer size, can be empty if nothing arrives).
    Never raises ESerialTimeout — empty result means nothing arrived.

  Usage:
    Port := TSerialPort.Create;
    Port.Open('COM3', TSerialConfig.Make(115200));
    Port.Write(TEncoding.ASCII.GetBytes('AT'#13));
    Data := Port.Read(2, 500);     // wait for "OK"
    Port.Close;
    Port.Free;
}

interface

uses
  System.SysUtils,
  System.Diagnostics,
  System.SyncObjs,
  Winapi.Windows,
  Serial.Types;

type
  TSerialPort = class(TObject, ISerialPort)
  private
    FHandle:         THandle;
    FLock:           TCriticalSection;
    FConfig:         TSerialConfig;
    FPortName:       string;
    FWriteTimeoutMs: Integer;

    // IInterface — non-reference-counted so the caller owns the object
    function QueryInterface(const IID: TGUID; out Obj): HResult; stdcall;
    function _AddRef:  Integer; stdcall;
    function _Release: Integer; stdcall;

    procedure SetTimeouts(AInterByteMs, ATotalMs: Integer);
    procedure SetTimeoutsImmediate;  // return whatever is buffered right now
    procedure CheckOpen;
  public
    constructor Create;
    destructor  Destroy; override;

    procedure Open(const APort: string; const AConfig: TSerialConfig);
    procedure Close;
    procedure Flush;

    function Write(const AData: TBytes): Integer;
    function Read(ACount: Integer; ATimeoutMs: Integer = 1000): TBytes;
    function ReadAvailable(ATimeoutMs: Integer = 50): TBytes;

    function IsOpen: Boolean;

    property Config:         TSerialConfig read FConfig;
    property PortName:       string        read FPortName;
    property WriteTimeoutMs: Integer       read FWriteTimeoutMs write FWriteTimeoutMs;
  end;

implementation

{ TSerialPort — IInterface (non-reference-counted) }

function TSerialPort.QueryInterface(const IID: TGUID; out Obj): HResult;
begin
  if GetInterface(IID, Obj) then Result := S_OK
  else Result := E_NOINTERFACE;
end;
function TSerialPort._AddRef:  Integer; begin Result := -1; end;
function TSerialPort._Release: Integer; begin Result := -1; end;

{ TSerialPort }

constructor TSerialPort.Create;
begin
  inherited;
  FHandle         := INVALID_HANDLE_VALUE;
  FLock           := TCriticalSection.Create;
  FWriteTimeoutMs := 1000;
end;

destructor TSerialPort.Destroy;
begin
  Close;
  FLock.Free;
  inherited;
end;

procedure TSerialPort.CheckOpen;
begin
  if FHandle = INVALID_HANDLE_VALUE then
    raise ESerialError.Create('Serial port is not open');
end;

procedure TSerialPort.SetTimeouts(AInterByteMs, ATotalMs: Integer);
var
  LTO: TCommTimeouts;
begin
  LTO.ReadIntervalTimeout         := AInterByteMs;
  LTO.ReadTotalTimeoutMultiplier  := 0;
  LTO.ReadTotalTimeoutConstant    := ATotalMs;
  LTO.WriteTotalTimeoutMultiplier := 0;
  LTO.WriteTotalTimeoutConstant   := FWriteTimeoutMs;
  SetCommTimeouts(FHandle, LTO);
end;

procedure TSerialPort.SetTimeoutsImmediate;
var
  LTO: TCommTimeouts;
begin
  // MAXDWORD + 0/0 = return immediately with buffered bytes
  LTO.ReadIntervalTimeout         := MAXDWORD;
  LTO.ReadTotalTimeoutMultiplier  := 0;
  LTO.ReadTotalTimeoutConstant    := 0;
  LTO.WriteTotalTimeoutMultiplier := 0;
  LTO.WriteTotalTimeoutConstant   := FWriteTimeoutMs;
  SetCommTimeouts(FHandle, LTO);
end;

procedure TSerialPort.Open(const APort: string; const AConfig: TSerialConfig);
var
  LPortName: string;
  LDCB:      TDCB;
begin
  FLock.Enter;
  try
    if FHandle <> INVALID_HANDLE_VALUE then
      Close;

    if APort.StartsWith('\\') then
      LPortName := APort
    else
      LPortName := '\\.\' + APort;

    FHandle := CreateFile(PChar(LPortName),
                          GENERIC_READ or GENERIC_WRITE,
                          0, nil, OPEN_EXISTING,
                          FILE_ATTRIBUTE_NORMAL, 0);
    if FHandle = INVALID_HANDLE_VALUE then
      raise ESerialError.CreateFmt('Cannot open %s: %s',
              [APort, SysErrorMessage(GetLastError)]);

    if not GetCommState(FHandle, LDCB) then
    begin
      CloseHandle(FHandle); FHandle := INVALID_HANDLE_VALUE;
      raise ESerialError.CreateFmt('GetCommState failed on %s: %s',
              [APort, SysErrorMessage(GetLastError)]);
    end;

    LDCB.DCBlength := SizeOf(TDCB);
    LDCB.BaudRate  := AConfig.BaudRate;
    LDCB.ByteSize  := AConfig.DataBits;
    LDCB.Flags     := 1;  // fBinary=1, no flow control
    if AConfig.Parity <> 'N' then
      LDCB.Flags := LDCB.Flags or 2;
    case AConfig.StopBits of
      2: LDCB.StopBits := TWOSTOPBITS;
    else LDCB.StopBits := ONESTOPBIT;
    end;
    case AConfig.Parity of
      'E': LDCB.Parity := EVENPARITY;
      'O': LDCB.Parity := ODDPARITY;
    else   LDCB.Parity := NOPARITY;
    end;

    if not SetCommState(FHandle, LDCB) then
    begin
      CloseHandle(FHandle); FHandle := INVALID_HANDLE_VALUE;
      raise ESerialError.CreateFmt('SetCommState failed on %s: %s',
              [APort, SysErrorMessage(GetLastError)]);
    end;

    SetTimeouts(50, 1000);
    PurgeComm(FHandle, PURGE_RXCLEAR or PURGE_TXCLEAR);

    FConfig   := AConfig;
    FPortName := APort;
  finally
    FLock.Leave;
  end;
end;

procedure TSerialPort.Close;
begin
  FLock.Enter;
  try
    if FHandle <> INVALID_HANDLE_VALUE then
    begin
      CloseHandle(FHandle);
      FHandle := INVALID_HANDLE_VALUE;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TSerialPort.Flush;
begin
  FLock.Enter;
  try
    CheckOpen;
    PurgeComm(FHandle, PURGE_RXCLEAR or PURGE_TXCLEAR);
  finally
    FLock.Leave;
  end;
end;

function TSerialPort.Write(const AData: TBytes): Integer;
var
  LWritten: DWORD;
begin
  if Length(AData) = 0 then Exit(0);
  FLock.Enter;
  try
    CheckOpen;
    if not WriteFile(FHandle, AData[0], Length(AData), LWritten, nil) then
      raise ESerialError.CreateFmt('Write failed: %s', [SysErrorMessage(GetLastError)]);
    if LWritten <> DWORD(Length(AData)) then
      raise ESerialError.Create('Write incomplete');
    Result := LWritten;
  finally
    FLock.Leave;
  end;
end;

function TSerialPort.Read(ACount: Integer; ATimeoutMs: Integer): TBytes;
var
  LTotal: Integer;
  LRead:  DWORD;
begin
  FLock.Enter;
  try
    CheckOpen;
    // 50ms inter-byte silence, ATimeoutMs total per ReadFile call.
    // Each call renews the total timeout, so this works correctly for
    // responses that arrive in a single burst (typical for serial protocols).
    SetTimeouts(50, ATimeoutMs);
    SetLength(Result, ACount);
    LTotal := 0;
    while LTotal < ACount do
    begin
      if not ReadFile(FHandle, Result[LTotal], ACount - LTotal, LRead, nil) then
        raise ESerialError.CreateFmt('Read failed: %s', [SysErrorMessage(GetLastError)]);
      if LRead = 0 then
        raise ESerialTimeout.Create('Serial read timeout');
      Inc(LTotal, LRead);
    end;
    SetLength(Result, LTotal);
  finally
    FLock.Leave;
  end;
end;

function TSerialPort.ReadAvailable(ATimeoutMs: Integer): TBytes;
var
  LBuf:  array[0..255] of Byte;
  LRead: DWORD;
begin
  FLock.Enter;
  try
    CheckOpen;
    // 20ms inter-byte + ATimeoutMs total: returns after 20ms silence or
    // ATimeoutMs max.  Good for framer thread polling.
    SetTimeouts(20, ATimeoutMs);
    SetLength(Result, 0);
    if not ReadFile(FHandle, LBuf[0], SizeOf(LBuf), LRead, nil) then
      raise ESerialError.CreateFmt('ReadAvailable failed: %s', [SysErrorMessage(GetLastError)]);
    if LRead > 0 then
    begin
      SetLength(Result, LRead);
      Move(LBuf[0], Result[0], LRead);
    end;
  finally
    FLock.Leave;
  end;
end;

function TSerialPort.IsOpen: Boolean;
begin
  Result := FHandle <> INVALID_HANDLE_VALUE;
end;

end.
