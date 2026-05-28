unit Serial.Types;

{
  Common types for the Serial/COM library.
}

interface

uses
  System.SysUtils;

type
  // ── Port configuration ──────────────────────────────────────────────────────
  TSerialConfig = record
    BaudRate: Integer;
    DataBits: Integer;
    Parity:   Char;    // 'N' None, 'E' Even, 'O' Odd
    StopBits: Integer; // 1 or 2

    class function Default: TSerialConfig; static;
    class function Make(ABaudRate: Integer; ADataBits: Integer = 8;
                        AParity: Char = 'N'; AStopBits: Integer = 1): TSerialConfig; static;
  end;

  // ── Frame detection strategies ──────────────────────────────────────────────
  TFrameMode = (
    fmDelimiter,    // fire when Delimiter byte sequence found (delimiter stripped)
    fmFixedLength,  // fire every FixedLength bytes
    fmLengthPrefix, // first PrefixBytes bytes encode payload length (big-endian); prefix stripped
    fmTimeout       // fire after SilenceMs of no new bytes (requires Start)
  );

  // ── Exceptions ──────────────────────────────────────────────────────────────
  ESerialError   = class(Exception);
  ESerialTimeout = class(ESerialError);

  // ── Abstract port interface ─────────────────────────────────────────────────
  // Any byte-stream transport (Windows COM, Bluetooth, TCP bridge…) can
  // implement this interface so TSerialFramer works on all platforms.
  ISerialPort = interface
    ['{D2E3F4A5-B6C7-4891-A023-456789ABCDEF}']
    function  Write(const AData: TBytes): Integer;
    // Return whatever bytes arrive within ATimeoutMs; empty = nothing arrived.
    function  ReadAvailable(ATimeoutMs: Integer): TBytes;
    function  IsOpen: Boolean;
  end;

implementation

class function TSerialConfig.Default: TSerialConfig;
begin
  Result.BaudRate := 9600;
  Result.DataBits := 8;
  Result.Parity   := 'N';
  Result.StopBits := 1;
end;

class function TSerialConfig.Make(ABaudRate, ADataBits: Integer;
                                   AParity: Char; AStopBits: Integer): TSerialConfig;
begin
  Result.BaudRate := ABaudRate;
  Result.DataBits := ADataBits;
  Result.Parity   := AParity;
  Result.StopBits := AStopBits;
end;

end.
