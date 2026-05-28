unit NMEA.Parser;

{
  NMEA 0183 sentence parser.

  Supported sentences (any talker prefix — GP, GN, GL, GA, etc.):
    RMC  Recommended Minimum (time, position, speed, course, date)
    GGA  Fix data (position, quality, satellites, HDOP, altitude)
    GLL  Geographic position
    VTG  Track made good and ground speed

  GSV and unknown sentence types are forwarded to OnUnknown.

  Checksum rules:
    - Sentence with a valid *XX checksum → parsed.
    - Sentence without a checksum (*XX absent) → accepted (some sensors omit it).
    - Sentence with a wrong checksum → ENMEAChecksum raised.

  Usage with TSerialFramer:
    Parser := TNMEAParser.Create;
    Parser.OnRMC := procedure(const R: TGPRMCData) begin ... end;
    Parser.OnGGA := procedure(const G: TGPGGAData) begin ... end;

    Framer.FrameMode := fmDelimiter;      // default CRLF delimiter
    Framer.OnFrame :=
      procedure(const AFrame: TBytes)
      begin
        Parser.Feed(TEncoding.ASCII.GetString(AFrame));
      end;
    Framer.Start;

  Usage with Android Bluetooth (BluePortV2):
    BluePort.OnDataRx :=
      procedure(Data: TBytes; Len: Integer)
      begin
        Parser.FeedBytes(Copy(Data, 0, Len));
      end;

  Testing without hardware:
    Parser.Feed('$GPRMC,123519,A,4807.038,N,...*6A');
    Parser.FeedBytes(TEncoding.ASCII.GetBytes('$GPGGA,...*47'#13#10));
}

interface

uses
  System.SysUtils,
  System.DateUtils,
  NMEA.Types;

type
  TNMEARMCEvent = reference to procedure(const ARMC: TGPRMCData);
  TNMEAGGAEvent = reference to procedure(const AGGA: TGPGGAData);
  TNMEAGLLEvent = reference to procedure(const AGLL: TGPGLLData);
  TNMEAVTGEvent = reference to procedure(const AVTG: TGPVTGData);
  TNMEARawEvent = reference to procedure(const AType: TNMEASentenceType;
                                          const ARaw: string);

  TNMEAParser = class
  private
    FOnRMC:     TNMEARMCEvent;
    FOnGGA:     TNMEAGGAEvent;
    FOnGLL:     TNMEAGLLEvent;
    FOnVTG:     TNMEAVTGEvent;
    FOnUnknown: TNMEARawEvent;
    FFS:        TFormatSettings;  // decimal separator fixed to '.'

    function  ValidateChecksum(const ASentence: string): Boolean;
    function  SentenceType(const AID: string): TNMEASentenceType;
    function  ParseTime(const AField: string): TDateTime;
    function  ParseDate(const AField: string): TDateTime;
    function  ParseCoord(const AValue, AHemisphere: string): Double;
    function  ParseFloat(const AField: string): Double;
    function  ParseInt(const AField: string): Integer;
    procedure SplitFields(const ASentence: string; out AFields: TArray<string>);

    procedure ParseRMC(const AFields: TArray<string>);
    procedure ParseGGA(const AFields: TArray<string>);
    procedure ParseGLL(const AFields: TArray<string>);
    procedure ParseVTG(const AFields: TArray<string>);
  public
    constructor Create;

    // Feed one NMEA line; leading '$' and trailing CR/LF stripped automatically.
    // Raises ENMEAChecksum if checksum present but wrong.
    procedure Feed(const ALine: string);

    // Feed raw byte buffer; splits on LF, calls Feed for each non-empty line.
    procedure FeedBytes(const AData: TBytes);

    property OnRMC:     TNMEARMCEvent read FOnRMC     write FOnRMC;
    property OnGGA:     TNMEAGGAEvent read FOnGGA     write FOnGGA;
    property OnGLL:     TNMEAGLLEvent read FOnGLL     write FOnGLL;
    property OnVTG:     TNMEAVTGEvent read FOnVTG     write FOnVTG;
    property OnUnknown: TNMEARawEvent read FOnUnknown write FOnUnknown;
  end;

// Compute the XOR checksum of a sentence body (no $ or *XX needed).
function NMEAChecksum(const ABody: string): Byte;
// Return the two-hex-digit checksum string for appending after *.
function NMEAChecksumHex(const ABody: string): string;

implementation

{ Utilities }

function NMEAChecksum(const ABody: string): Byte;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Length(ABody) do
    Result := Result xor Ord(ABody[I]);
end;

function NMEAChecksumHex(const ABody: string): string;
begin
  Result := IntToHex(NMEAChecksum(ABody), 2);
end;

{ TNMEAParser }

constructor TNMEAParser.Create;
begin
  inherited;
  FFS := TFormatSettings.Create('en-US');
  FFS.DecimalSeparator  := '.';
  FFS.ThousandSeparator := ',';
end;

function TNMEAParser.ValidateChecksum(const ASentence: string): Boolean;
var
  S:      string;
  LStar:  Integer;
  LBody:  string;
  LCheck: Integer;
begin
  S := ASentence.Trim;
  if S.StartsWith('$') then Delete(S, 1, 1);

  LStar := Pos('*', S);
  if LStar = 0 then Exit(True);  // no checksum present — accept
  if Length(S) < LStar + 2 then Exit(False);

  LBody  := Copy(S, 1, LStar - 1);
  LCheck := StrToIntDef('$' + Copy(S, LStar + 1, 2), -1);
  if LCheck < 0 then Exit(False);

  Result := NMEAChecksum(LBody) = Byte(LCheck);
end;

function TNMEAParser.SentenceType(const AID: string): TNMEASentenceType;
var
  LType: string;
begin
  // AID example: GPRMC, GNRMC, GPGGA, etc.
  // Talker = first 2 chars (GP, GN, GL, GA, GB…)
  // Sentence type = chars 3-5
  if Length(AID) < 5 then Exit(nstUnknown);
  LType := Copy(AID, 3, 3);

  if      LType = 'RMC' then Result := nstRMC
  else if LType = 'GGA' then Result := nstGGA
  else if LType = 'GLL' then Result := nstGLL
  else if LType = 'VTG' then Result := nstVTG
  else if LType = 'GSV' then Result := nstGSV
  else                        Result := nstUnknown;
end;

procedure TNMEAParser.SplitFields(const ASentence: string;
                                   out AFields: TArray<string>);
var
  S:     string;
  LStar: Integer;
begin
  S := ASentence.Trim;
  if S.StartsWith('$') then Delete(S, 1, 1);
  LStar := Pos('*', S);
  if LStar > 0 then
    S := Copy(S, 1, LStar - 1);
  AFields := S.Split([',']);
end;

function TNMEAParser.ParseTime(const AField: string): TDateTime;
var
  LH, LM, LS: Integer;
begin
  if Length(AField) < 6 then Exit(0);
  LH := StrToIntDef(Copy(AField, 1, 2), 0);
  LM := StrToIntDef(Copy(AField, 3, 2), 0);
  LS := StrToIntDef(Copy(AField, 5, 2), 0);
  try
    Result := EncodeTime(LH, LM, LS, 0);
  except
    Result := 0;
  end;
end;

function TNMEAParser.ParseDate(const AField: string): TDateTime;
var
  LD, LM, LY: Integer;
begin
  if Length(AField) < 6 then Exit(0);
  LD := StrToIntDef(Copy(AField, 1, 2), 1);
  LM := StrToIntDef(Copy(AField, 3, 2), 1);
  LY := StrToIntDef(Copy(AField, 5, 2), 0);
  if LY < 80 then LY := 2000 + LY   // 00..79 → 2000..2079
  else            LY := 1900 + LY;  // 80..99 → 1980..1999
  try
    Result := EncodeDate(LY, LM, LD);
  except
    Result := 0;
  end;
end;

function TNMEAParser.ParseCoord(const AValue, AHemisphere: string): Double;
var
  LRaw: Double;
  LDeg: Integer;
begin
  if AValue = '' then Exit(0);
  LRaw := StrToFloatDef(AValue, 0, FFS);
  // NMEA format: DDDMM.MMMMM — integer degrees = Trunc(raw/100)
  LDeg   := Trunc(LRaw / 100);
  Result := LDeg + (LRaw - LDeg * 100) / 60;
  if (AHemisphere = 'S') or (AHemisphere = 'W') then
    Result := -Result;
end;

function TNMEAParser.ParseFloat(const AField: string): Double;
begin
  if AField = '' then Exit(0);
  Result := StrToFloatDef(AField, 0, FFS);
end;

function TNMEAParser.ParseInt(const AField: string): Integer;
begin
  Result := StrToIntDef(AField, 0);
end;

{ Sentence parsers }

procedure TNMEAParser.ParseRMC(const AFields: TArray<string>);
var
  LData: TGPRMCData;
begin
  // Minimum required: [0]=ID [1]=time [2]=status [3]=lat [4]=N/S
  // [5]=lon [6]=E/W [7]=speed [8]=course [9]=date
  if Length(AFields) < 10 then Exit;

  LData.TimeUTC := ParseTime(AFields[1]);
  if AFields[2] = 'A' then LData.Status := nsActive
  else                     LData.Status := nsVoid;
  LData.Latitude   := ParseCoord(AFields[3], AFields[4]);
  LData.Longitude  := ParseCoord(AFields[5], AFields[6]);
  LData.SpeedKnots := ParseFloat(AFields[7]);
  LData.CourseDeg  := ParseFloat(AFields[8]);
  LData.DateUTC    := ParseDate(AFields[9]);

  LData.MagVariation := 0;
  if Length(AFields) > 10 then
    LData.MagVariation := ParseFloat(AFields[10]);
  if (Length(AFields) > 11) and (AFields[11] = 'W') then
    LData.MagVariation := -Abs(LData.MagVariation);

  if Assigned(FOnRMC) then FOnRMC(LData);
end;

procedure TNMEAParser.ParseGGA(const AFields: TArray<string>);
var
  LData: TGPGGAData;
  LQual: Integer;
begin
  // [0]=ID [1]=time [2]=lat [3]=N/S [4]=lon [5]=E/W
  // [6]=quality [7]=sats [8]=HDOP [9]=alt [10]=M [11]=geoid [12]=M
  if Length(AFields) < 10 then Exit;

  LData.TimeUTC       := ParseTime(AFields[1]);
  LData.Latitude      := ParseCoord(AFields[2], AFields[3]);
  LData.Longitude     := ParseCoord(AFields[4], AFields[5]);
  LQual               := ParseInt(AFields[6]);
  if (LQual >= Ord(Low(TNMEAFixQuality))) and
     (LQual <= Ord(High(TNMEAFixQuality))) then
    LData.FixQuality  := TNMEAFixQuality(LQual)
  else
    LData.FixQuality  := nfNoFix;
  LData.NumSatellites := ParseInt(AFields[7]);
  LData.HDOP          := ParseFloat(AFields[8]);
  LData.AltitudeM     := ParseFloat(AFields[9]);
  LData.GeoidHeightM  := 0;
  if Length(AFields) > 11 then
    LData.GeoidHeightM := ParseFloat(AFields[11]);

  if Assigned(FOnGGA) then FOnGGA(LData);
end;

procedure TNMEAParser.ParseGLL(const AFields: TArray<string>);
var
  LData: TGPGLLData;
begin
  // [0]=ID [1]=lat [2]=N/S [3]=lon [4]=E/W [5]=time [6]=status (optional)
  if Length(AFields) < 6 then Exit;

  LData.Latitude  := ParseCoord(AFields[1], AFields[2]);
  LData.Longitude := ParseCoord(AFields[3], AFields[4]);
  LData.TimeUTC   := ParseTime(AFields[5]);
  LData.Status    := nsVoid;
  if (Length(AFields) > 6) and (AFields[6] = 'A') then
    LData.Status := nsActive;

  if Assigned(FOnGLL) then FOnGLL(LData);
end;

procedure TNMEAParser.ParseVTG(const AFields: TArray<string>);
var
  LData: TGPVTGData;
begin
  // [0]=ID [1]=course_true [2]=T [3]=course_mag [4]=M
  // [5]=speed_knots [6]=N [7]=speed_kmh [8]=K
  if Length(AFields) < 8 then Exit;

  LData.CourseTrueDeg     := ParseFloat(AFields[1]);
  LData.CourseMagneticDeg := ParseFloat(AFields[3]);
  LData.SpeedKnots        := ParseFloat(AFields[5]);
  LData.SpeedKmH          := ParseFloat(AFields[7]);

  if Assigned(FOnVTG) then FOnVTG(LData);
end;

{ Public interface }

procedure TNMEAParser.Feed(const ALine: string);
var
  LLine:   string;
  LFields: TArray<string>;
  LSType:  TNMEASentenceType;
begin
  LLine := ALine.Trim;
  if LLine = '' then Exit;

  if not ValidateChecksum(LLine) then
    raise ENMEAChecksum.CreateFmt('NMEA checksum error: %s', [LLine]);

  SplitFields(LLine, LFields);
  if Length(LFields) < 1 then Exit;

  LSType := SentenceType(LFields[0]);

  case LSType of
    nstRMC: ParseRMC(LFields);
    nstGGA: ParseGGA(LFields);
    nstGLL: ParseGLL(LFields);
    nstVTG: ParseVTG(LFields);
  else
    if Assigned(FOnUnknown) then
      FOnUnknown(LSType, ALine);
  end;
end;

procedure TNMEAParser.FeedBytes(const AData: TBytes);
var
  LStr:   string;
  LLines: TArray<string>;
  LLine:  string;
  LClean: string;
begin
  if Length(AData) = 0 then Exit;
  LStr   := TEncoding.ASCII.GetString(AData);
  LLines := LStr.Split([#10]);
  for LLine in LLines do
  begin
    LClean := LLine.Trim.TrimRight([#13]);
    if LClean <> '' then
      Feed(LClean);
  end;
end;

end.
