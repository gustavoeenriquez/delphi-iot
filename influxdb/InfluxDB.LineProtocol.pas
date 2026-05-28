unit InfluxDB.LineProtocol;

{
  InfluxDB Line Protocol builder.

  TInfluxPoint assembles a single data point using a fluent interface.
  TInfluxBatch accumulates multiple points for a single HTTP write call.

  Line Protocol format:
    measurement[,tagKey=tagValue...] fieldKey=fieldValue[,...] [timestamp]

  Field value encoding:
    Integer:  42i          (mandatory 'i' suffix)
    Float:    3.14         (no suffix; always uses '.' as decimal separator)
    Boolean:  true / false
    String:   "hello"      (double-quoted; internal quotes and backslashes escaped)

  Escaping rules:
    Measurement:       , and <space> are escaped with a leading backslash
    Tag keys/values:   , = and <space> are escaped
    Field keys:        , = and <space> are escaped
    Field strings:     \ and " are escaped
    Backslash is always escaped first to avoid double-escaping.

  Tags are sorted alphabetically on Build() for optimal InfluxDB series-key locality.
  Timestamps are optional; when omitted the server assigns nanosecond-precision wall-clock time.

  Example:
    P := TInfluxPoint.Create('cpu')
           .Tag('host', 'server01')
           .Tag('region', 'us-east')
           .FieldFloat('usage', 0.75)
           .FieldInt('cores', 4)
           .TimestampNow(ipSeconds);
    Writeln(P.Build);
    // → cpu,host=server01,region=us-east usage=0.75,cores=4i 1716825600
    P.Free;

  Batch example:
    Batch := TInfluxBatch.Create;
    Batch.Add(TInfluxPoint.Create('temp').Tag('sensor','A').FieldFloat('value', 23.5));
    Batch.Add(TInfluxPoint.Create('temp').Tag('sensor','B').FieldFloat('value', 24.1));
    // Batch.Add takes ownership and frees the point after building.
    Client.WriteBatch(Batch);
    Batch.Free;
}

interface

uses
  System.SysUtils,
  System.Classes,
  System.DateUtils,
  System.Generics.Collections,
  System.Generics.Defaults;

type
  TInfluxPrecision = (
    ipNanoseconds,   // ns
    ipMicroseconds,  // us
    ipMilliseconds,  // ms
    ipSeconds        // s
  );

  EInfluxError = class(Exception);

  TInfluxPoint = class
  private
    FMeasurement:  string;
    FTags:         TArray<TPair<string, string>>;
    FFields:       TArray<string>;
    FTimestamp:    Int64;
    FHasTimestamp: Boolean;

    class function EscapeMeasurement(const S: string): string; static;
    class function EscapeTag(const S: string): string; static;
    class function EscapeFieldKey(const S: string): string; static;
    class function EscapeFieldStr(const S: string): string; static;
    procedure AppendField(const AEncoded: string);
  public
    constructor Create(const AMeasurement: string);

    // Fluent builders — each returns Self for chaining.
    function Tag(const AKey, AValue: string): TInfluxPoint;
    function FieldInt(const AKey: string; AValue: Int64): TInfluxPoint;
    function FieldFloat(const AKey: string; AValue: Double): TInfluxPoint;
    function FieldBool(const AKey: string; AValue: Boolean): TInfluxPoint;
    function FieldStr(const AKey, AValue: string): TInfluxPoint;
    function Timestamp(AValue: Int64): TInfluxPoint;
    function TimestampNow(APrecision: TInfluxPrecision = ipSeconds): TInfluxPoint;

    // Build the complete line protocol string.
    // Raises EInfluxError if no fields have been added.
    function Build: string;

    class function NowSeconds: Int64; static;
    class function NowMillis:  Int64; static;
  end;

  TInfluxBatch = class
  private
    FLines: TStringList;
  public
    constructor Create;
    destructor  Destroy; override;

    // Takes ownership of APoint — frees it after building its line.
    procedure Add(APoint: TInfluxPoint);
    // Add a raw pre-built line protocol string.
    procedure AddLine(const ALine: string);
    // Join all lines with LF.
    function  Build: string;
    function  Count: Integer;
    procedure Clear;
  end;

const
  InfluxPrecisionStr: array[TInfluxPrecision] of string = ('ns', 'us', 'ms', 's');

implementation

{ Escaping helpers }

class function TInfluxPoint.EscapeMeasurement(const S: string): string;
begin
  Result := S
    .Replace('\', '\\')
    .Replace(',', '\,')
    .Replace(' ', '\ ');
end;

class function TInfluxPoint.EscapeTag(const S: string): string;
begin
  Result := S
    .Replace('\', '\\')
    .Replace(',', '\,')
    .Replace('=', '\=')
    .Replace(' ', '\ ');
end;

class function TInfluxPoint.EscapeFieldKey(const S: string): string;
begin
  Result := S
    .Replace('\', '\\')
    .Replace(',', '\,')
    .Replace('=', '\=')
    .Replace(' ', '\ ');
end;

class function TInfluxPoint.EscapeFieldStr(const S: string): string;
begin
  // Escape backslash before double-quote to avoid double-escaping.
  Result := S
    .Replace('\', '\\')
    .Replace('"', '\"');
end;

{ TInfluxPoint }

constructor TInfluxPoint.Create(const AMeasurement: string);
begin
  inherited Create;
  FMeasurement  := AMeasurement;
  FHasTimestamp := False;
  FTimestamp    := 0;
end;

procedure TInfluxPoint.AppendField(const AEncoded: string);
begin
  SetLength(FFields, Length(FFields) + 1);
  FFields[High(FFields)] := AEncoded;
end;

function TInfluxPoint.Tag(const AKey, AValue: string): TInfluxPoint;
begin
  SetLength(FTags, Length(FTags) + 1);
  FTags[High(FTags)] := TPair<string, string>.Create(AKey, AValue);
  Result := Self;
end;

function TInfluxPoint.FieldInt(const AKey: string; AValue: Int64): TInfluxPoint;
begin
  AppendField(EscapeFieldKey(AKey) + '=' + IntToStr(AValue) + 'i');
  Result := Self;
end;

function TInfluxPoint.FieldFloat(const AKey: string; AValue: Double): TInfluxPoint;
var
  LFS: TFormatSettings;
begin
  LFS                  := TFormatSettings.Create('en-US');
  LFS.DecimalSeparator := '.';
  AppendField(EscapeFieldKey(AKey) + '=' +
              FloatToStrF(AValue, ffGeneral, 15, 0, LFS));
  Result := Self;
end;

function TInfluxPoint.FieldBool(const AKey: string; AValue: Boolean): TInfluxPoint;
begin
  if AValue then AppendField(EscapeFieldKey(AKey) + '=true')
  else           AppendField(EscapeFieldKey(AKey) + '=false');
  Result := Self;
end;

function TInfluxPoint.FieldStr(const AKey, AValue: string): TInfluxPoint;
begin
  AppendField(EscapeFieldKey(AKey) + '="' + EscapeFieldStr(AValue) + '"');
  Result := Self;
end;

function TInfluxPoint.Timestamp(AValue: Int64): TInfluxPoint;
begin
  FTimestamp    := AValue;
  FHasTimestamp := True;
  Result := Self;
end;

class function TInfluxPoint.NowSeconds: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

class function TInfluxPoint.NowMillis: Int64;
begin
  Result := DateTimeToUnix(Now, False) * 1000;
end;

function TInfluxPoint.TimestampNow(APrecision: TInfluxPrecision): TInfluxPoint;
begin
  case APrecision of
    ipSeconds:      Result := Timestamp(NowSeconds);
    ipMilliseconds: Result := Timestamp(NowMillis);
    ipMicroseconds: Result := Timestamp(NowMillis * 1000);
    ipNanoseconds:  Result := Timestamp(NowMillis * 1000000);
  else
    Result := Self;
  end;
end;

function TInfluxPoint.Build: string;
var
  I:      Integer;
  LSorted: TArray<TPair<string, string>>;
begin
  if Length(FFields) = 0 then
    raise EInfluxError.Create('TInfluxPoint requires at least one field');

  // Measurement
  Result := EscapeMeasurement(FMeasurement);

  // Tags — sorted alphabetically for optimal InfluxDB series-key locality
  LSorted := Copy(FTags);
  TArray.Sort<TPair<string, string>>(LSorted,
    TComparer<TPair<string, string>>.Construct(
      function(const A, B: TPair<string, string>): Integer
      begin
        Result := CompareStr(A.Key, B.Key);
      end));
  for I := 0 to High(LSorted) do
    Result := Result + ',' +
              EscapeTag(LSorted[I].Key) + '=' + EscapeTag(LSorted[I].Value);

  // Space + fields
  Result := Result + ' ';
  for I := 0 to High(FFields) do
  begin
    if I > 0 then Result := Result + ',';
    Result := Result + FFields[I];
  end;

  // Timestamp (optional)
  if FHasTimestamp then
    Result := Result + ' ' + IntToStr(FTimestamp);
end;

{ TInfluxBatch }

constructor TInfluxBatch.Create;
begin
  inherited;
  FLines := TStringList.Create;
end;

destructor TInfluxBatch.Destroy;
begin
  FLines.Free;
  inherited;
end;

procedure TInfluxBatch.Add(APoint: TInfluxPoint);
begin
  try
    FLines.Add(APoint.Build);
  finally
    APoint.Free;
  end;
end;

procedure TInfluxBatch.AddLine(const ALine: string);
begin
  FLines.Add(ALine);
end;

function TInfluxBatch.Build: string;
var
  I: Integer;
begin
  if FLines.Count = 0 then Exit('');
  Result := FLines[0];
  for I := 1 to FLines.Count - 1 do
    Result := Result + #10 + FLines[I];
end;

function TInfluxBatch.Count: Integer;
begin
  Result := FLines.Count;
end;

procedure TInfluxBatch.Clear;
begin
  FLines.Clear;
end;

end.
