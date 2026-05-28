program NMEADemo;

{$APPTYPE CONSOLE}
{$R *.res}

{
  NMEA 0183 parser self-test — no hardware required.

  All tests feed sentences directly via Feed / FeedBytes.
  Standard NMEA 0183 examples with verified checksums.

  Tests:
    1. Checksum utilities — NMEAChecksumHex for known bodies
    2. Checksum validation — valid sentence, tampered, no-checksum
    3. $GPRMC (active fix) — lat/lon/speed/course/date/time
    4. $GPRMC (void) — status = nsVoid
    5. $GPGGA — satellites / HDOP / altitude / geoid height
    6. $GPGLL — lat/lon/time/status
    7. $GPVTG — course / speed knots / speed km/h
    8. GN-prefix (multi-constellation) — GNRMC and GNGGA
    9. Unknown sentence — $GPGSV fires OnUnknown with nstGSV
   10. FeedBytes — multi-sentence CRLF-delimited stream
}

uses
  System.SysUtils,
  System.DateUtils,
  NMEA.Types   in 'NMEA.Types.pas',
  NMEA.Parser  in 'NMEA.Parser.pas';

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// ── Test 1: Checksum utilities ────────────────────────────────────────────────

procedure TestChecksumUtils;
begin
  Writeln('--- Test 1: Checksum utilities ---');
  // Pre-verified against known NMEA 0183 standard examples
  Chk('GPRMC body → 6A',  NMEAChecksumHex('GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W') = '6A');
  Chk('GPGGA body → 47',  NMEAChecksumHex('GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,') = '47');
  Chk('GPVTG body → 48',  NMEAChecksumHex('GPVTG,054.7,T,034.4,M,005.5,N,010.2,K') = '48');
end;

// ── Test 2: Checksum validation ───────────────────────────────────────────────

procedure TestChecksumValidation;
var
  Parser: TNMEAParser;
  LGot:   Integer;
begin
  Writeln;
  Writeln('--- Test 2: Checksum validation ---');
  Parser := TNMEAParser.Create;
  try
    Parser.OnRMC := procedure(const R: TGPRMCData) begin end; // absorb

    // Valid sentence passes
    Parser.Feed('$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A');
    Chk('Valid sentence accepted', True);

    // Tampered checksum raises ENMEAChecksum
    LGot := 0;
    try
      Parser.Feed('$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6B');
    except
      on ENMEAChecksum do Inc(LGot);
    end;
    Chk('Wrong checksum raises ENMEAChecksum', LGot = 1);

    // Sentence without checksum accepted
    Parser.Feed('$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W');
    Chk('No-checksum sentence accepted', True);
  finally
    Parser.Free;
  end;
end;

// ── Test 3: $GPRMC — active fix ───────────────────────────────────────────────

procedure TestGPRMCActive;
var
  Parser: TNMEAParser;
  LFired: Boolean;
  LData:  TGPRMCData;
begin
  Writeln;
  Writeln('--- Test 3: $GPRMC — active fix ---');
  LFired := False;
  Parser := TNMEAParser.Create;
  try
    Parser.OnRMC := procedure(const R: TGPRMCData)
      begin LFired := True; LData := R; end;

    Parser.Feed('$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A');

    Chk('OnRMC fired',                LFired);
    Chk('Status = Active',            LData.Status = nsActive);
    Chk('Latitude  ≈ 48.1173°N',      Abs(LData.Latitude  - 48.1173) < 0.0001);
    Chk('Longitude ≈ 11.5167°E',      Abs(LData.Longitude - 11.5167) < 0.0001);
    Chk('Speed ≈ 22.4 kt',            Abs(LData.SpeedKnots - 22.4)   < 0.01);
    Chk('Course ≈ 84.4°',             Abs(LData.CourseDeg  - 84.4)   < 0.01);
    Chk('Date = 1994-03-23',          FormatDateTime('yyyy-mm-dd', LData.DateUTC) = '1994-03-23');
    Chk('Time = 12:35:19',            FormatDateTime('hh:nn:ss',   LData.TimeUTC) = '12:35:19');
  finally
    Parser.Free;
  end;
end;

// ── Test 4: $GPRMC — void ─────────────────────────────────────────────────────

procedure TestGPRMCVoid;
var
  Parser: TNMEAParser;
  LData:  TGPRMCData;
begin
  Writeln;
  Writeln('--- Test 4: $GPRMC — void ---');
  Parser := TNMEAParser.Create;
  try
    Parser.OnRMC := procedure(const R: TGPRMCData) begin LData := R; end;
    // $GPRMC,000000,V,...*31  — checksum verified
    Parser.Feed('$GPRMC,000000,V,,,,,,,010100,,*31');
    Chk('Status = Void', LData.Status = nsVoid);
  finally
    Parser.Free;
  end;
end;

// ── Test 5: $GPGGA ────────────────────────────────────────────────────────────

procedure TestGPGGA;
var
  Parser: TNMEAParser;
  LFired: Boolean;
  LData:  TGPGGAData;
begin
  Writeln;
  Writeln('--- Test 5: $GPGGA ---');
  LFired := False;
  Parser := TNMEAParser.Create;
  try
    Parser.OnGGA := procedure(const G: TGPGGAData)
      begin LFired := True; LData := G; end;

    Parser.Feed('$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47');

    Chk('OnGGA fired',                  LFired);
    Chk('FixQuality = GPS',             LData.FixQuality = nfGPS);
    Chk('NumSatellites = 8',            LData.NumSatellites = 8);
    Chk('HDOP ≈ 0.9',                   Abs(LData.HDOP - 0.9) < 0.001);
    Chk('AltitudeM ≈ 545.4 m',         Abs(LData.AltitudeM - 545.4) < 0.01);
    Chk('GeoidHeightM ≈ 46.9 m',        Abs(LData.GeoidHeightM - 46.9) < 0.01);
  finally
    Parser.Free;
  end;
end;

// ── Test 6: $GPGLL ────────────────────────────────────────────────────────────

procedure TestGPGLL;
var
  Parser: TNMEAParser;
  LFired: Boolean;
  LData:  TGPGLLData;
begin
  Writeln;
  Writeln('--- Test 6: $GPGLL ---');
  // $GPGLL,4916.45,N,12311.12,W,225444,A  — checksum = 31
  LFired := False;
  Parser := TNMEAParser.Create;
  try
    Parser.OnGLL := procedure(const G: TGPGLLData)
      begin LFired := True; LData := G; end;

    Parser.Feed('$GPGLL,4916.45,N,12311.12,W,225444,A*31');

    Chk('OnGLL fired',               LFired);
    Chk('Status = Active',           LData.Status = nsActive);
    Chk('Latitude  ≈  49.2742°N',    Abs(LData.Latitude  -   49.2742) < 0.0001);
    Chk('Longitude ≈ -123.1853°W',   Abs(LData.Longitude - (-123.1853)) < 0.0001);
    Chk('Time = 22:54:44',           FormatDateTime('hh:nn:ss', LData.TimeUTC) = '22:54:44');
  finally
    Parser.Free;
  end;
end;

// ── Test 7: $GPVTG ────────────────────────────────────────────────────────────

procedure TestGPVTG;
var
  Parser: TNMEAParser;
  LFired: Boolean;
  LData:  TGPVTGData;
begin
  Writeln;
  Writeln('--- Test 7: $GPVTG ---');
  LFired := False;
  Parser := TNMEAParser.Create;
  try
    Parser.OnVTG := procedure(const V: TGPVTGData)
      begin LFired := True; LData := V; end;

    Parser.Feed('$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K*48');

    Chk('OnVTG fired',              LFired);
    Chk('CourseTrueDeg ≈ 54.7°',    Abs(LData.CourseTrueDeg     - 54.7) < 0.01);
    Chk('CourseMagneticDeg ≈ 34.4°',Abs(LData.CourseMagneticDeg - 34.4) < 0.01);
    Chk('SpeedKnots ≈ 5.5',         Abs(LData.SpeedKnots        -  5.5) < 0.01);
    Chk('SpeedKmH ≈ 10.2',          Abs(LData.SpeedKmH          - 10.2) < 0.01);
  finally
    Parser.Free;
  end;
end;

// ── Test 8: GN-prefix (multi-constellation) ───────────────────────────────────

procedure TestGNPrefix;
var
  Parser:    TNMEAParser;
  RMCFired:  Boolean;
  GGAFired:  Boolean;
begin
  Writeln;
  Writeln('--- Test 8: GN-prefix (multi-constellation) ---');
  // GNRMC checksum = GPRMC xor P xor N = 6A xor 50 xor 4E = 74
  // GNGGA checksum = GPGGA xor P xor N = 47 xor 50 xor 4E = 59
  RMCFired := False;
  GGAFired := False;
  Parser := TNMEAParser.Create;
  try
    Parser.OnRMC := procedure(const R: TGPRMCData) begin RMCFired := True; end;
    Parser.OnGGA := procedure(const G: TGPGGAData) begin GGAFired := True; end;

    Parser.Feed('$GNRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*74');
    Parser.Feed('$GNGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*59');

    Chk('GNRMC fires OnRMC', RMCFired);
    Chk('GNGGA fires OnGGA', GGAFired);
  finally
    Parser.Free;
  end;
end;

// ── Test 9: Unknown sentence → OnUnknown ─────────────────────────────────────

procedure TestUnknown;
var
  Parser:   TNMEAParser;
  LFired:   Boolean;
  LType:    TNMEASentenceType;
begin
  Writeln;
  Writeln('--- Test 9: Unknown / unhandled sentence → OnUnknown ---');
  LFired := False;
  Parser := TNMEAParser.Create;
  try
    Parser.OnUnknown := procedure(const AType: TNMEASentenceType; const ARaw: string)
      begin LFired := True; LType := AType; end;

    // $GPGSV is recognised as nstGSV but not parsed — forwarded to OnUnknown
    // No checksum so we don't have to hardcode one
    Parser.Feed('$GPGSV,2,1,08,01,40,083,46');

    Chk('OnUnknown fired for GPGSV',  LFired);
    Chk('Sentence type = nstGSV',     LType = nstGSV);
  finally
    Parser.Free;
  end;
end;

// ── Test 10: FeedBytes — multi-sentence CRLF stream ──────────────────────────

procedure TestFeedBytes;
var
  Parser:    TNMEAParser;
  RMCCount:  Integer;
  GGACount:  Integer;
  VTGCount:  Integer;
  Stream:    TBytes;
const
  CRLF = #13#10;
begin
  Writeln;
  Writeln('--- Test 10: FeedBytes — multi-sentence stream ---');
  RMCCount := 0; GGACount := 0; VTGCount := 0;
  Parser := TNMEAParser.Create;
  try
    Parser.OnRMC := procedure(const R: TGPRMCData) begin Inc(RMCCount); end;
    Parser.OnGGA := procedure(const G: TGPGGAData) begin Inc(GGACount); end;
    Parser.OnVTG := procedure(const V: TGPVTGData) begin Inc(VTGCount); end;

    Stream := TEncoding.ASCII.GetBytes(
      '$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A' + CRLF +
      '$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47' + CRLF +
      '$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K*48' + CRLF);

    Parser.FeedBytes(Stream);

    Chk('RMC parsed from stream',  RMCCount = 1);
    Chk('GGA parsed from stream',  GGACount = 1);
    Chk('VTG parsed from stream',  VTGCount = 1);
  finally
    Parser.Free;
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== NMEA 0183 Parser Test ===');
  Writeln;

  TestChecksumUtils;
  TestChecksumValidation;
  TestGPRMCActive;
  TestGPRMCVoid;
  TestGPGGA;
  TestGPGLL;
  TestGPVTG;
  TestGNPrefix;
  TestUnknown;
  TestFeedBytes;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
