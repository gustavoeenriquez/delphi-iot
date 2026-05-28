unit Serial.Framer;

{
  Serial frame detector.

  Four modes controlled by FrameMode:

    fmDelimiter    Fires when Delimiter byte sequence is found.
                   Delimiter is stripped from the returned frame.
                   Default delimiter: CR LF ($0D $0A).

    fmFixedLength  Fires every FixedLength bytes exactly.

    fmLengthPrefix First PrefixBytes (1/2/4) bytes carry the payload length
                   as a big-endian unsigned integer.  Fires with payload only
                   (prefix stripped).

    fmTimeout      Fires after SilenceMs of no new bytes.
                   Requires Start; the background thread detects the silence.

  Callbacks fire outside the internal lock, so it is safe to call
  InjectBytes or Write from within OnFrame.

  Testing without hardware:
    Framer := TSerialFramer.Create(nil);     // nil = no port
    Framer.InjectBytes([...]);               // feed bytes directly
    // For fmTimeout, also call Start so the silence-detection thread runs.

  Normal usage (Windows COM port):
    Port := TSerialPort.Create;
    Port.Open('COM3', TSerialConfig.Make(115200));
    Framer := TSerialFramer.Create(Port);   // TSerialPort implements ISerialPort
    Framer.FrameMode := fmDelimiter;
    Framer.OnFrame := procedure(const F: TBytes) begin ... end;
    Framer.Start;
    ...
    Framer.Stop;
    Framer.Free;
    Port.Free;

  Android Bluetooth (BluePortV2 or any source that pushes bytes):
    Framer := TSerialFramer.Create(nil);    // nil = no polling thread read
    Framer.FrameMode := fmDelimiter;
    Framer.OnFrame := ...;
    // Wire the Bluetooth receive event to InjectBytes:
    BluePort.OnDataRx :=
      procedure(Data: TBytes; Len: Integer)
      begin
        Framer.InjectBytes(Copy(Data, 0, Len));
      end;
    // For fmTimeout, also call Framer.Start so silence detection runs.
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Math,
  System.Diagnostics,
  Serial.Types;

type
  TFrameReceivedEvent = reference to procedure(const AFrame: TBytes);

  TSerialFramer = class
  private
    FPort:           ISerialPort;   // external, not owned
    FThread:         TThread;
    FLock:           TCriticalSection;
    FAccum:          TBytes;
    FAccumLen:       Integer;
    FLastByteWatch:  TStopwatch;
    // LengthPrefix state
    FPrefixRead:         Integer;
    FExpectedLen:        Integer;
    // Settings
    FOnFrame:            TFrameReceivedEvent;
    FFrameMode:          TFrameMode;
    FDelimiter:          TBytes;
    FFixedLength:        Integer;
    FPrefixBytes:        Integer;
    FSilenceMs:          Integer;
    FMaxFrameSize:       Integer;

    procedure ProcessBytes(const AData: TBytes; ACount: Integer;
                            var AFireList: TArray<TBytes>);
    procedure ProcessByte(AB: Byte; var AFireList: TArray<TBytes>);
    procedure CollectFrame(var AFireList: TArray<TBytes>);
    procedure ResetAccum;
    procedure FireAll(const AFireList: TArray<TBytes>);
    function  GetIsRunning: Boolean;
  public
    constructor Create(APort: ISerialPort = nil);
    destructor  Destroy; override;

    // Start background thread (required for fmTimeout; optional for others)
    procedure Start;
    // Stop background thread; waits for it to finish
    procedure Stop;

    function Write(const AData: TBytes): Integer;
    // Feed bytes directly into the framer (testing or manual pumping)
    procedure InjectBytes(const AData: TBytes);

    property OnFrame:      TFrameReceivedEvent read FOnFrame      write FOnFrame;
    property FrameMode:    TFrameMode          read FFrameMode    write FFrameMode;
    property Delimiter:    TBytes              read FDelimiter    write FDelimiter;
    property FixedLength:  Integer             read FFixedLength  write FFixedLength;
    property PrefixBytes:  Integer             read FPrefixBytes  write FPrefixBytes;
    property SilenceMs:    Integer             read FSilenceMs    write FSilenceMs;
    property MaxFrameSize: Integer             read FMaxFrameSize write FMaxFrameSize;
    property IsRunning:    Boolean             read GetIsRunning;
  end;

implementation

// ── Background thread ─────────────────────────────────────────────────────────

type
  TFramerThread = class(TThread)
  private
    FFramer: TSerialFramer;
  protected
    procedure Execute; override;
  public
    constructor Create(AFramer: TSerialFramer);
  end;

constructor TFramerThread.Create(AFramer: TSerialFramer);
begin
  FFramer          := AFramer;
  FreeOnTerminate  := False;
  inherited Create(False);
end;

procedure TFramerThread.Execute;
var
  LData:     TBytes;
  LFireList: TArray<TBytes>;
  LCanFire:  Boolean;
  LPollMs:   Integer;
begin
  LPollMs := IfThen(FFramer.FFrameMode = fmTimeout,
                    Max(5, Min(20, FFramer.FSilenceMs div 4)),
                    20);

  while not Terminated do
  begin
    // Read from port when available
    if Assigned(FFramer.FPort) and FFramer.FPort.IsOpen then
    begin
      try
        LData := FFramer.FPort.ReadAvailable(LPollMs);
      except
        LData := nil; // port error / closing
      end;
      if Length(LData) > 0 then
        FFramer.InjectBytes(LData);
    end
    else
      Sleep(LPollMs);

    // Silence detection for fmTimeout (works even with nil port — testing)
    if FFramer.FFrameMode = fmTimeout then
    begin
      SetLength(LFireList, 0);
      LCanFire := False;
      FFramer.FLock.Enter;
      try
        if (FFramer.FAccumLen > 0) and
           (FFramer.FLastByteWatch.ElapsedMilliseconds >= FFramer.FSilenceMs) then
        begin
          FFramer.CollectFrame(LFireList);
          LCanFire := Length(LFireList) > 0;
        end;
      finally
        FFramer.FLock.Leave;
      end;
      if LCanFire then
        FFramer.FireAll(LFireList);
    end;
  end;
end;

{ TSerialFramer }

constructor TSerialFramer.Create(APort: ISerialPort);
begin
  inherited Create;
  FPort         := APort;
  FLock         := TCriticalSection.Create;
  FFrameMode    := fmDelimiter;
  FSilenceMs    := 50;
  FFixedLength  := 1;
  FPrefixBytes  := 2;
  FMaxFrameSize := 4096;
  // Default delimiter: CRLF
  SetLength(FDelimiter, 2);
  FDelimiter[0] := $0D;
  FDelimiter[1] := $0A;
  SetLength(FAccum, FMaxFrameSize + 16);
  ResetAccum;
  FLastByteWatch := TStopwatch.StartNew;
end;

destructor TSerialFramer.Destroy;
begin
  Stop;
  FLock.Free;
  inherited;
end;

procedure TSerialFramer.ResetAccum;
begin
  FAccumLen    := 0;
  FPrefixRead  := 0;
  FExpectedLen := 0;
end;

procedure TSerialFramer.CollectFrame(var AFireList: TArray<TBytes>);
var
  LFrame: TBytes;
begin
  if FAccumLen > 0 then
  begin
    SetLength(LFrame, FAccumLen);
    Move(FAccum[0], LFrame[0], FAccumLen);
    SetLength(AFireList, Length(AFireList) + 1);
    AFireList[High(AFireList)] := LFrame;
  end;
  ResetAccum;
end;

procedure TSerialFramer.ProcessByte(AB: Byte; var AFireList: TArray<TBytes>);
var
  LDelLen: Integer;
  LMatch:  Boolean;
  I:       Integer;
begin
  // Overflow guard
  if FAccumLen >= FMaxFrameSize then
    ResetAccum;

  FAccum[FAccumLen] := AB;
  Inc(FAccumLen);

  case FFrameMode of

    fmDelimiter:
    begin
      LDelLen := Length(FDelimiter);
      if (LDelLen > 0) and (FAccumLen >= LDelLen) then
      begin
        LMatch := True;
        for I := 0 to LDelLen - 1 do
          if FAccum[FAccumLen - LDelLen + I] <> FDelimiter[I] then
          begin
            LMatch := False;
            Break;
          end;
        if LMatch then
        begin
          Dec(FAccumLen, LDelLen); // strip delimiter
          CollectFrame(AFireList); // resets accumulator
        end;
      end;
    end;

    fmFixedLength:
    begin
      if FAccumLen >= FFixedLength then
        CollectFrame(AFireList);
    end;

    fmLengthPrefix:
    begin
      if FPrefixRead < FPrefixBytes then
      begin
        Inc(FPrefixRead);
        if FPrefixRead = FPrefixBytes then
        begin
          FExpectedLen := 0;
          for I := 0 to FPrefixBytes - 1 do
            FExpectedLen := (FExpectedLen shl 8) or FAccum[I];
          if (FExpectedLen <= 0) or (FExpectedLen > FMaxFrameSize) then
          begin
            ResetAccum; // invalid length field
            Exit;
          end;
        end;
      end
      else if (FExpectedLen > 0) and
              (FAccumLen >= FPrefixBytes + FExpectedLen) then
      begin
        // Shift payload to front (strip prefix in-place)
        Move(FAccum[FPrefixBytes], FAccum[0], FExpectedLen);
        FAccumLen := FExpectedLen;
        CollectFrame(AFireList);
      end;
    end;

    fmTimeout:
      ; // Just accumulate; silence detection is in TFramerThread.Execute

  end;
end;

procedure TSerialFramer.ProcessBytes(const AData: TBytes; ACount: Integer;
                                      var AFireList: TArray<TBytes>);
var
  I: Integer;
begin
  for I := 0 to ACount - 1 do
    ProcessByte(AData[I], AFireList);
end;

procedure TSerialFramer.FireAll(const AFireList: TArray<TBytes>);
var
  LFrame: TBytes;
begin
  if Assigned(FOnFrame) then
    for LFrame in AFireList do
      FOnFrame(LFrame);
end;

procedure TSerialFramer.InjectBytes(const AData: TBytes);
var
  LFireList: TArray<TBytes>;
begin
  if Length(AData) = 0 then Exit;
  SetLength(LFireList, 0);
  FLock.Enter;
  try
    FLastByteWatch := TStopwatch.StartNew;
    ProcessBytes(AData, Length(AData), LFireList);
  finally
    FLock.Leave;
  end;
  FireAll(LFireList); // outside lock
end;

function TSerialFramer.Write(const AData: TBytes): Integer;
begin
  if not Assigned(FPort) then
    raise ESerialError.Create('No port assigned to framer');
  Result := FPort.Write(AData);
end;

procedure TSerialFramer.Start;
begin
  if Assigned(FThread) then Exit;
  if Length(FAccum) < FMaxFrameSize + 16 then
    SetLength(FAccum, FMaxFrameSize + 16);
  FThread := TFramerThread.Create(Self);
end;

procedure TSerialFramer.Stop;
begin
  if not Assigned(FThread) then Exit;
  FThread.Terminate;
  FThread.WaitFor;
  FreeAndNil(FThread);
end;

function TSerialFramer.GetIsRunning: Boolean;
begin
  Result := Assigned(FThread) and not FThread.Finished;
end;

end.
