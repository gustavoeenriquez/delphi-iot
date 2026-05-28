unit Prometheus.Types;

interface

uses
  System.SysUtils,
  System.Classes,
  System.Generics.Collections,
  System.SyncObjs,
  System.Math;

type
  // ── Label set ───────────────────────────────────────────────────────────────
  TLabelSet = record
  private
    FNames:  TArray<string>;
    FValues: TArray<string>;
  public
    function Add(const AName, AValue: string): TLabelSet;
    function Serialize: string;                                 // {k="v",...} or ''
    function SerializeWith(const AName, AValue: string): string; // append extra label
    function IsEmpty: Boolean;
  end;

  // ── Abstract base ────────────────────────────────────────────────────────────
  TPrometheusMetric = class
  protected
    FName: string;
    FHelp: string;
    FLock: TCriticalSection;
  public
    constructor Create(const AName, AHelp: string);
    destructor Destroy; override;
    function TypeName: string; virtual; abstract;
    function Expose: string; virtual; abstract;
    property Name: string read FName;
  end;

  // ── Counter ─────────────────────────────────────────────────────────────────
  TPrometheusCounter = class(TPrometheusMetric)
  private
    FValues: TDictionary<string, Double>;
    procedure AdjustValue(const AKey: string; ADelta: Double);
  public
    constructor Create(const AName, AHelp: string);
    destructor Destroy; override;
    procedure IncBy(ADelta: Double = 1.0); overload;
    procedure IncBy(const ALabels: TLabelSet; ADelta: Double = 1.0); overload;
    function Value: Double; overload;
    function Value(const ALabels: TLabelSet): Double; overload;
    function TypeName: string; override;
    function Expose: string; override;
  end;

  // ── Gauge ────────────────────────────────────────────────────────────────────
  TPrometheusGauge = class(TPrometheusMetric)
  private
    FValues: TDictionary<string, Double>;
    procedure AdjustValue(const AKey: string; ADelta: Double);
  public
    constructor Create(const AName, AHelp: string);
    destructor Destroy; override;
    procedure SetTo(AValue: Double); overload;
    procedure SetTo(const ALabels: TLabelSet; AValue: Double); overload;
    procedure IncBy(ADelta: Double = 1.0); overload;
    procedure IncBy(const ALabels: TLabelSet; ADelta: Double = 1.0); overload;
    procedure DecBy(ADelta: Double = 1.0); overload;
    procedure DecBy(const ALabels: TLabelSet; ADelta: Double = 1.0); overload;
    function Value: Double; overload;
    function Value(const ALabels: TLabelSet): Double; overload;
    function TypeName: string; override;
    function Expose: string; override;
  end;

  // ── Histogram ───────────────────────────────────────────────────────────────
  THistogramSample = class
  public
    Labels:       TLabelSet;
    BucketCounts: TArray<Int64>;  // Length = len(FBuckets)+1; last slot = +Inf
    Sum:          Double;
    Count:        Int64;
    constructor Create(const ALabels: TLabelSet; ABucketCount: Integer);
  end;

  TPrometheusHistogram = class(TPrometheusMetric)
  private
    FBuckets: TArray<Double>;
    FSamples: TObjectDictionary<string, THistogramSample>;
    function BoundStr(AVal: Double): string;
  public
    constructor Create(const AName, AHelp: string; const ABuckets: TArray<Double>);
    destructor Destroy; override;
    procedure Observe(AValue: Double); overload;
    procedure Observe(const ALabels: TLabelSet; AValue: Double); overload;
    function TypeName: string; override;
    function Expose: string; override;
    class function LinearBuckets(AStart, AWidth: Double; ACount: Integer): TArray<Double>;
    class function ExponentialBuckets(AStart, AFactor: Double; ACount: Integer): TArray<Double>;
    class function DefaultBuckets: TArray<Double>;
  end;

  // ── Registry ─────────────────────────────────────────────────────────────────
  TPrometheusRegistry = class
  private
    FMetrics: TObjectList<TPrometheusMetric>;
    FLock:    TCriticalSection;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Register(AMetric: TPrometheusMetric);
    function Expose: string;
  end;

implementation

// ── Float helpers ─────────────────────────────────────────────────────────────

function FmtFloat(AVal: Double): string;
var FS: TFormatSettings;
begin
  if IsNaN(AVal) then Exit('NaN');
  if IsInfinite(AVal) then begin if AVal > 0 then Exit('+Inf') else Exit('-Inf'); end;
  if AVal = 0.0 then Exit('0');
  FS := TFormatSettings.Invariant;
  if (Frac(AVal) = 0.0) and (Abs(AVal) < 1e15) then
    Result := IntToStr(Trunc(AVal))
  else
    Result := FloatToStrF(AVal, ffGeneral, 15, 0, FS);
end;

// ── TLabelSet ─────────────────────────────────────────────────────────────────

function TLabelSet.Add(const AName, AValue: string): TLabelSet;
var N: Integer;
begin
  N := Length(FNames);
  Result.FNames  := Copy(FNames,  0, N);
  Result.FValues := Copy(FValues, 0, N);
  SetLength(Result.FNames,  N + 1);
  SetLength(Result.FValues, N + 1);
  Result.FNames[N]  := AName;
  Result.FValues[N] := AValue;
end;

function TLabelSet.Serialize: string;
var SB: TStringBuilder; I: Integer;
begin
  if Length(FNames) = 0 then Exit('');
  SB := TStringBuilder.Create;
  try
    SB.Append('{');
    for I := 0 to High(FNames) do
    begin
      if I > 0 then SB.Append(',');
      SB.Append(FNames[I]).Append('="').Append(FValues[I]).Append('"');
    end;
    SB.Append('}');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function TLabelSet.SerializeWith(const AName, AValue: string): string;
var SB: TStringBuilder; I: Integer;
begin
  SB := TStringBuilder.Create;
  try
    SB.Append('{');
    for I := 0 to High(FNames) do
      SB.Append(FNames[I]).Append('="').Append(FValues[I]).Append('",');
    SB.Append(AName).Append('="').Append(AValue).Append('"');
    SB.Append('}');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function TLabelSet.IsEmpty: Boolean;
begin
  Result := Length(FNames) = 0;
end;

// ── TPrometheusMetric ─────────────────────────────────────────────────────────

constructor TPrometheusMetric.Create(const AName, AHelp: string);
begin
  inherited Create;
  FName := AName;
  FHelp := AHelp;
  FLock := TCriticalSection.Create;
end;

destructor TPrometheusMetric.Destroy;
begin
  FLock.Free;
  inherited;
end;

// ── TPrometheusCounter ────────────────────────────────────────────────────────

constructor TPrometheusCounter.Create(const AName, AHelp: string);
begin
  inherited Create(AName, AHelp);
  FValues := TDictionary<string, Double>.Create;
end;

destructor TPrometheusCounter.Destroy;
begin
  FValues.Free;
  inherited;
end;

procedure TPrometheusCounter.AdjustValue(const AKey: string; ADelta: Double);
var LVal: Double;
begin
  FLock.Acquire;
  try
    if not FValues.TryGetValue(AKey, LVal) then LVal := 0;
    FValues.AddOrSetValue(AKey, LVal + ADelta);
  finally
    FLock.Release;
  end;
end;

procedure TPrometheusCounter.IncBy(ADelta: Double);
begin
  AdjustValue('', ADelta);
end;

procedure TPrometheusCounter.IncBy(const ALabels: TLabelSet; ADelta: Double);
begin
  AdjustValue(ALabels.Serialize, ADelta);
end;

function TPrometheusCounter.Value: Double;
begin
  FLock.Acquire;
  try
    if not FValues.TryGetValue('', Result) then Result := 0;
  finally
    FLock.Release;
  end;
end;

function TPrometheusCounter.Value(const ALabels: TLabelSet): Double;
begin
  FLock.Acquire;
  try
    if not FValues.TryGetValue(ALabels.Serialize, Result) then Result := 0;
  finally
    FLock.Release;
  end;
end;

function TPrometheusCounter.TypeName: string;
begin
  Result := 'counter';
end;

function TPrometheusCounter.Expose: string;
var SB: TStringBuilder; LKey: string; LVal: Double;
begin
  SB := TStringBuilder.Create;
  try
    SB.Append('# HELP ').Append(FName).Append(' ').Append(FHelp).Append(#10);
    SB.Append('# TYPE ').Append(FName).Append(' counter').Append(#10);
    FLock.Acquire;
    try
      for LKey in FValues.Keys do
      begin
        FValues.TryGetValue(LKey, LVal);
        SB.Append(FName).Append(LKey).Append(' ').Append(FmtFloat(LVal)).Append(#10);
      end;
    finally
      FLock.Release;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

// ── TPrometheusGauge ──────────────────────────────────────────────────────────

constructor TPrometheusGauge.Create(const AName, AHelp: string);
begin
  inherited Create(AName, AHelp);
  FValues := TDictionary<string, Double>.Create;
end;

destructor TPrometheusGauge.Destroy;
begin
  FValues.Free;
  inherited;
end;

procedure TPrometheusGauge.AdjustValue(const AKey: string; ADelta: Double);
var LVal: Double;
begin
  FLock.Acquire;
  try
    if not FValues.TryGetValue(AKey, LVal) then LVal := 0;
    FValues.AddOrSetValue(AKey, LVal + ADelta);
  finally
    FLock.Release;
  end;
end;

procedure TPrometheusGauge.SetTo(AValue: Double);
begin
  FLock.Acquire;
  try
    FValues.AddOrSetValue('', AValue);
  finally
    FLock.Release;
  end;
end;

procedure TPrometheusGauge.SetTo(const ALabels: TLabelSet; AValue: Double);
begin
  FLock.Acquire;
  try
    FValues.AddOrSetValue(ALabels.Serialize, AValue);
  finally
    FLock.Release;
  end;
end;

procedure TPrometheusGauge.IncBy(ADelta: Double);
begin
  AdjustValue('', ADelta);
end;

procedure TPrometheusGauge.IncBy(const ALabels: TLabelSet; ADelta: Double);
begin
  AdjustValue(ALabels.Serialize, ADelta);
end;

procedure TPrometheusGauge.DecBy(ADelta: Double);
begin
  AdjustValue('', -ADelta);
end;

procedure TPrometheusGauge.DecBy(const ALabels: TLabelSet; ADelta: Double);
begin
  AdjustValue(ALabels.Serialize, -ADelta);
end;

function TPrometheusGauge.Value: Double;
begin
  FLock.Acquire;
  try
    if not FValues.TryGetValue('', Result) then Result := 0;
  finally
    FLock.Release;
  end;
end;

function TPrometheusGauge.Value(const ALabels: TLabelSet): Double;
begin
  FLock.Acquire;
  try
    if not FValues.TryGetValue(ALabels.Serialize, Result) then Result := 0;
  finally
    FLock.Release;
  end;
end;

function TPrometheusGauge.TypeName: string;
begin
  Result := 'gauge';
end;

function TPrometheusGauge.Expose: string;
var SB: TStringBuilder; LKey: string; LVal: Double;
begin
  SB := TStringBuilder.Create;
  try
    SB.Append('# HELP ').Append(FName).Append(' ').Append(FHelp).Append(#10);
    SB.Append('# TYPE ').Append(FName).Append(' gauge').Append(#10);
    FLock.Acquire;
    try
      for LKey in FValues.Keys do
      begin
        FValues.TryGetValue(LKey, LVal);
        SB.Append(FName).Append(LKey).Append(' ').Append(FmtFloat(LVal)).Append(#10);
      end;
    finally
      FLock.Release;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

// ── THistogramSample ──────────────────────────────────────────────────────────

constructor THistogramSample.Create(const ALabels: TLabelSet; ABucketCount: Integer);
begin
  inherited Create;
  Labels := ALabels;
  SetLength(BucketCounts, ABucketCount);
  Sum   := 0;
  Count := 0;
end;

// ── TPrometheusHistogram ──────────────────────────────────────────────────────

constructor TPrometheusHistogram.Create(const AName, AHelp: string;
  const ABuckets: TArray<Double>);
begin
  inherited Create(AName, AHelp);
  FBuckets := Copy(ABuckets);
  FSamples := TObjectDictionary<string, THistogramSample>.Create([doOwnsValues]);
end;

destructor TPrometheusHistogram.Destroy;
begin
  FSamples.Free;
  inherited;
end;

function TPrometheusHistogram.BoundStr(AVal: Double): string;
var FS: TFormatSettings;
begin
  FS := TFormatSettings.Invariant;
  if (Frac(AVal) = 0.0) and (AVal >= 0) and (AVal < 1e15) then
    Result := IntToStr(Trunc(AVal))
  else
    Result := FloatToStrF(AVal, ffGeneral, 15, 0, FS);
end;

procedure TPrometheusHistogram.Observe(AValue: Double);
begin
  Observe(Default(TLabelSet), AValue);
end;

procedure TPrometheusHistogram.Observe(const ALabels: TLabelSet; AValue: Double);
var LKey: string; LS: THistogramSample; I: Integer;
begin
  LKey := ALabels.Serialize;
  FLock.Acquire;
  try
    if not FSamples.TryGetValue(LKey, LS) then
    begin
      LS := THistogramSample.Create(ALabels, Length(FBuckets) + 1);
      FSamples.Add(LKey, LS);
    end;
    for I := 0 to High(FBuckets) do
      if AValue <= FBuckets[I] then
        Inc(LS.BucketCounts[I]);
    Inc(LS.BucketCounts[Length(FBuckets)]);   // +Inf always
    LS.Sum := LS.Sum + AValue;
    Inc(LS.Count);
  finally
    FLock.Release;
  end;
end;

function TPrometheusHistogram.TypeName: string;
begin
  Result := 'histogram';
end;

function TPrometheusHistogram.Expose: string;
var SB: TStringBuilder; LKey, LBKey: string; LS: THistogramSample; I: Integer;
begin
  SB := TStringBuilder.Create;
  try
    SB.Append('# HELP ').Append(FName).Append(' ').Append(FHelp).Append(#10);
    SB.Append('# TYPE ').Append(FName).Append(' histogram').Append(#10);
    FLock.Acquire;
    try
      for LKey in FSamples.Keys do
      begin
        FSamples.TryGetValue(LKey, LS);
        for I := 0 to High(FBuckets) do
        begin
          LBKey := LS.Labels.SerializeWith('le', BoundStr(FBuckets[I]));
          SB.Append(FName).Append('_bucket').Append(LBKey)
            .Append(' ').Append(IntToStr(LS.BucketCounts[I])).Append(#10);
        end;
        LBKey := LS.Labels.SerializeWith('le', '+Inf');
        SB.Append(FName).Append('_bucket').Append(LBKey)
          .Append(' ').Append(IntToStr(LS.BucketCounts[Length(FBuckets)])).Append(#10);
        SB.Append(FName).Append('_sum').Append(LKey)
          .Append(' ').Append(FmtFloat(LS.Sum)).Append(#10);
        SB.Append(FName).Append('_count').Append(LKey)
          .Append(' ').Append(IntToStr(LS.Count)).Append(#10);
      end;
    finally
      FLock.Release;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

class function TPrometheusHistogram.LinearBuckets(AStart, AWidth: Double;
  ACount: Integer): TArray<Double>;
var I: Integer;
begin
  SetLength(Result, ACount);
  for I := 0 to ACount - 1 do
    Result[I] := AStart + AWidth * I;
end;

class function TPrometheusHistogram.ExponentialBuckets(AStart, AFactor: Double;
  ACount: Integer): TArray<Double>;
var I: Integer;
begin
  SetLength(Result, ACount);
  Result[0] := AStart;
  for I := 1 to ACount - 1 do
    Result[I] := Result[I - 1] * AFactor;
end;

class function TPrometheusHistogram.DefaultBuckets: TArray<Double>;
begin
  Result := [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10];
end;

// ── TPrometheusRegistry ───────────────────────────────────────────────────────

constructor TPrometheusRegistry.Create;
begin
  inherited Create;
  FMetrics := TObjectList<TPrometheusMetric>.Create(True);
  FLock    := TCriticalSection.Create;
end;

destructor TPrometheusRegistry.Destroy;
begin
  FLock.Free;
  FMetrics.Free;
  inherited;
end;

procedure TPrometheusRegistry.Register(AMetric: TPrometheusMetric);
begin
  FLock.Acquire;
  try
    FMetrics.Add(AMetric);
  finally
    FLock.Release;
  end;
end;

function TPrometheusRegistry.Expose: string;
var SB: TStringBuilder; M: TPrometheusMetric;
begin
  SB := TStringBuilder.Create;
  try
    FLock.Acquire;
    try
      for M in FMetrics do
        SB.Append(M.Expose);
    finally
      FLock.Release;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

end.
