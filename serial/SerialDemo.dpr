program SerialDemo;

{$APPTYPE CONSOLE}
{$R *.res}

{
  Serial framer self-test — no hardware required.

  All tests use InjectBytes to feed bytes directly into the framer.
  For fmTimeout, Start/Stop are called to enable the silence-detection thread.

  Tests:
    1. Delimiter mode (CRLF) — multiple frames, split across InjectBytes calls
    2. Delimiter mode — empty frames (lone delimiter) are silently skipped
    3. Fixed-length mode — partial + overflow
    4. LengthPrefix mode (2-byte big-endian)
    5. LengthPrefix mode (4-byte big-endian)
    6. Timeout mode (100 ms silence) — two frames separated by silence
    7. Overflow guard — frame larger than MaxFrameSize is discarded, next frame OK
}

uses
  System.SysUtils,
  System.SyncObjs,
  Serial.Types   in 'Serial.Types.pas',
  Serial.Port    in 'Serial.Port.pas',
  Serial.Framer  in 'Serial.Framer.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// Helper: build TBytes from open array of Byte
function B(const V: array of Byte): TBytes;
var I: Integer;
begin
  SetLength(Result, Length(V));
  for I := 0 to High(V) do Result[I] := V[I];
end;

// Collect received frames thread-safely
type
  TFrameCollector = class
  private
    FLock:   TCriticalSection;
    FFrames: TArray<TBytes>;
  public
    constructor Create;
    destructor  Destroy; override;
    procedure Receive(const AFrame: TBytes);
    function  Count: Integer;
    function  Frame(I: Integer): TBytes;
    procedure Clear;
  end;

constructor TFrameCollector.Create;
begin inherited; FLock := TCriticalSection.Create; end;
destructor  TFrameCollector.Destroy;
begin FLock.Free; inherited; end;
procedure TFrameCollector.Receive(const AFrame: TBytes);
begin
  FLock.Enter;
  try
    SetLength(FFrames, Length(FFrames) + 1);
    FFrames[High(FFrames)] := Copy(AFrame);
  finally FLock.Leave; end;
end;
function TFrameCollector.Count: Integer;
begin FLock.Enter; try Result := Length(FFrames); finally FLock.Leave; end; end;
function TFrameCollector.Frame(I: Integer): TBytes;
begin FLock.Enter; try Result := Copy(FFrames[I]); finally FLock.Leave; end; end;
procedure TFrameCollector.Clear;
begin FLock.Enter; try SetLength(FFrames, 0); finally FLock.Leave; end; end;

// ── Test 1: Delimiter (CRLF), split input ─────────────────────────────────────

procedure TestDelimiterSplit;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
begin
  Writeln('--- Test 1: Delimiter CRLF, split input ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil);
  try
    Framer.FrameMode := fmDelimiter;
    Framer.Delimiter := B([$0D, $0A]);
    Framer.OnFrame   := Col.Receive;

    // "HELLO\r\nWOR" then "LD\r\n"
    Framer.InjectBytes(TEncoding.ASCII.GetBytes('HELLO'#13#10'WOR'));
    Framer.InjectBytes(TEncoding.ASCII.GetBytes('LD'#13#10));

    Chk('Frame count = 2',         Col.Count = 2);
    Chk('Frame[0] = "HELLO"',      TEncoding.ASCII.GetString(Col.Frame(0)) = 'HELLO');
    Chk('Frame[1] = "WORLD"',      TEncoding.ASCII.GetString(Col.Frame(1)) = 'WORLD');
    Chk('No delimiter in frame',   (Length(Col.Frame(0)) = 5) and (Length(Col.Frame(1)) = 5));
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ── Test 2: Delimiter — empty frame skipped ───────────────────────────────────

procedure TestDelimiterEmpty;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
begin
  Writeln;
  Writeln('--- Test 2: Delimiter — empty frames skipped ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil);
  try
    Framer.FrameMode := fmDelimiter;
    Framer.Delimiter := B([$0A]);  // LF-only
    Framer.OnFrame   := Col.Receive;

    // Two real frames + a lone LF (empty frame)
    Framer.InjectBytes(TEncoding.ASCII.GetBytes('A'#10#10'BC'#10));

    Chk('Frame count = 2 (empty skipped)', Col.Count = 2);
    Chk('Frame[0] = "A"',   TEncoding.ASCII.GetString(Col.Frame(0)) = 'A');
    Chk('Frame[1] = "BC"',  TEncoding.ASCII.GetString(Col.Frame(1)) = 'BC');
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ── Test 3: Fixed length ──────────────────────────────────────────────────────

procedure TestFixedLength;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
begin
  Writeln;
  Writeln('--- Test 3: Fixed length = 4 ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil);
  try
    Framer.FrameMode   := fmFixedLength;
    Framer.FixedLength := 4;
    Framer.OnFrame     := Col.Receive;

    // 10 bytes → 2 complete frames (8 bytes), 2 bytes pending
    Framer.InjectBytes(B([1,2,3,4, 5,6,7,8, 9,10]));

    Chk('Frame count = 2',         Col.Count = 2);
    Chk('Frame[0] = [1,2,3,4]',   (Col.Frame(0)[0]=1) and (Col.Frame(0)[3]=4));
    Chk('Frame[1] = [5,6,7,8]',   (Col.Frame(1)[0]=5) and (Col.Frame(1)[3]=8));
    Chk('Frame length = 4',        (Length(Col.Frame(0))=4) and (Length(Col.Frame(1))=4));

    // Inject 2 more bytes to complete the pending frame
    Framer.InjectBytes(B([11,12]));
    Chk('Completed frame [9..12]', (Col.Count=3) and (Col.Frame(2)[0]=9) and (Col.Frame(2)[3]=12));
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ── Test 4: LengthPrefix 2-byte ───────────────────────────────────────────────

procedure TestLengthPrefix2;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
  Data:   TBytes;
begin
  Writeln;
  Writeln('--- Test 4: LengthPrefix 2-byte big-endian ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil);
  try
    Framer.FrameMode   := fmLengthPrefix;
    Framer.PrefixBytes := 2;
    Framer.OnFrame     := Col.Receive;

    // [0,3,'A','B','C'] [0,2,'X','Y']
    Data := B([0,3, Ord('A'),Ord('B'),Ord('C'),
               0,2, Ord('X'),Ord('Y')]);
    Framer.InjectBytes(Data);

    Chk('Frame count = 2',          Col.Count = 2);
    Chk('Frame[0] = "ABC"',         TEncoding.ASCII.GetString(Col.Frame(0)) = 'ABC');
    Chk('Frame[1] = "XY"',          TEncoding.ASCII.GetString(Col.Frame(1)) = 'XY');
    Chk('Prefix stripped len=3',    Length(Col.Frame(0)) = 3);
    Chk('Prefix stripped len=2',    Length(Col.Frame(1)) = 2);
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ── Test 5: LengthPrefix 4-byte ───────────────────────────────────────────────

procedure TestLengthPrefix4;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
  Data:   TBytes;
begin
  Writeln;
  Writeln('--- Test 5: LengthPrefix 4-byte big-endian ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil);
  try
    Framer.FrameMode   := fmLengthPrefix;
    Framer.PrefixBytes := 4;
    Framer.OnFrame     := Col.Receive;

    // [0,0,0,5, 'H','e','l','l','o']
    Data := B([0,0,0,5, Ord('H'),Ord('e'),Ord('l'),Ord('l'),Ord('o')]);
    Framer.InjectBytes(Data);

    Chk('Frame count = 1',      Col.Count = 1);
    Chk('Frame = "Hello"',      TEncoding.ASCII.GetString(Col.Frame(0)) = 'Hello');
    Chk('Len = 5',              Length(Col.Frame(0)) = 5);
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ── Test 6: Timeout mode ──────────────────────────────────────────────────────

procedure TestTimeout;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
begin
  Writeln;
  Writeln('--- Test 6: Timeout mode (100 ms silence) ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil); // nil port — thread only checks silence
  try
    Framer.FrameMode := fmTimeout;
    Framer.SilenceMs := 100;
    Framer.OnFrame   := Col.Receive;
    Framer.Start;

    Framer.InjectBytes(B([1,2,3]));
    Sleep(250); // wait > 100 ms for first frame

    Framer.InjectBytes(B([4,5]));
    Sleep(250); // wait for second frame

    Framer.Stop;

    Chk('2 frames received',       Col.Count = 2);
    if Col.Count >= 1 then
    begin
      Chk('Frame[0] = [1,2,3]',   (Length(Col.Frame(0))=3) and
                                    (Col.Frame(0)[0]=1) and (Col.Frame(0)[2]=3));
    end;
    if Col.Count >= 2 then
    begin
      Chk('Frame[1] = [4,5]',     (Length(Col.Frame(1))=2) and
                                    (Col.Frame(1)[0]=4) and (Col.Frame(1)[1]=5));
    end;
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ── Test 7: Overflow guard ────────────────────────────────────────────────────
//
// MaxFrameSize=5, delimiter=$FF.
// Injecting [1,2,3,4,5,6] with no delimiter:
//   bytes 1-5 fill the accumulator; byte 6 triggers overflow → reset, byte 6 stored first.
// Then inject [7,$FF] → delimiter fires frame [6,7].
// Bytes 1-5 are silently discarded by the overflow guard.

procedure TestOverflow;
var
  Framer: TSerialFramer;
  Col:    TFrameCollector;
begin
  Writeln;
  Writeln('--- Test 7: Overflow guard ---');
  Col    := TFrameCollector.Create;
  Framer := TSerialFramer.Create(nil);
  try
    Framer.FrameMode    := fmDelimiter;
    Framer.Delimiter    := B([$FF]);
    Framer.MaxFrameSize := 5;
    Framer.OnFrame      := Col.Receive;

    Framer.InjectBytes(B([1,2,3,4,5,6])); // byte 6 causes overflow reset
    Framer.InjectBytes(B([7, $FF]));       // frame [6,7] fires

    Chk('Overlong frame discarded (1 frame total)', Col.Count = 1);
    if Col.Count >= 1 then
    begin
      Chk('Post-overflow frame = [6,7]',
          (Length(Col.Frame(0)) = 2) and
          (Col.Frame(0)[0] = 6) and (Col.Frame(0)[1] = 7));
    end;
  finally
    Framer.Free;
    Col.Free;
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== Serial Framer Test ===');
  Writeln;

  TestDelimiterSplit;
  TestDelimiterEmpty;
  TestFixedLength;
  TestLengthPrefix2;
  TestLengthPrefix4;
  TestTimeout;
  TestOverflow;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
