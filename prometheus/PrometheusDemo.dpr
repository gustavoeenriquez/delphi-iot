program PrometheusDemo;

{$APPTYPE CONSOLE}
{$R *.res}

(*
  Prometheus exporter test suite.

  Tests:
    1. Counter  — IncBy (labeled / unlabeled), Value, Expose format
    2. Gauge    — SetTo, IncBy, DecBy (labeled / unlabeled), Expose format
    3. Histogram — LinearBuckets, ExponentialBuckets, DefaultBuckets,
                   Observe, cumulative bucket counts, Expose format
    4. Registry — Register, combined Expose
    5. Exporter — TIdHTTPServer serving /metrics; 200 OK; 404 for other paths
*)

uses
  System.SysUtils,
  System.Classes,
  IdHTTP,
  IdHTTPServer,
  Prometheus.Types    in 'Prometheus.Types.pas',
  Prometheus.Exporter in 'Prometheus.Exporter.pas';

const
  PROM_PORT = 19090;

var
  GPass, GFail: Integer;

procedure Chk(const ALabel: string; APass: Boolean);
begin
  if APass then begin Writeln('  [PASS] ', ALabel); Inc(GPass) end
  else          begin Writeln('  [FAIL] ', ALabel); Inc(GFail) end;
end;

// Shorthand: create a single-pair label set
function L(const AName, AValue: string): TLabelSet;
begin
  Result := Default(TLabelSet).Add(AName, AValue);
end;

// ── Test 1: Counter ───────────────────────────────────────────────────────────

procedure TestCounter;
var
  C:   TPrometheusCounter;
  Exp: string;
begin
  Writeln('--- Test 1: Counter ---');

  C := TPrometheusCounter.Create('http_requests_total', 'Total HTTP requests');
  try
    Chk('Value before IncBy = 0', C.Value = 0);

    C.IncBy;
    Chk('IncBy() → 1', C.Value = 1);

    C.IncBy(4);
    Chk('IncBy(4) → 5', C.Value = 5);

    C.IncBy(L('method', 'GET'),  3);
    C.IncBy(L('method', 'POST'), 7);
    Chk('GET  label = 3',          C.Value(L('method', 'GET'))  = 3);
    Chk('POST label = 7',          C.Value(L('method', 'POST')) = 7);
    Chk('Unlabeled unchanged = 5', C.Value = 5);

    Exp := C.Expose;
    Chk('Expose: # HELP line',               Exp.Contains('# HELP http_requests_total'));
    Chk('Expose: # TYPE counter',            Exp.Contains('# TYPE http_requests_total counter'));
    Chk('Expose: unlabeled value line',      Exp.Contains('http_requests_total 5'));
    Chk('Expose: labeled GET value line',    Exp.Contains('http_requests_total{method="GET"} 3'));
    Chk('Expose: labeled POST value line',   Exp.Contains('http_requests_total{method="POST"} 7'));
  finally
    C.Free;
  end;
end;

// ── Test 2: Gauge ─────────────────────────────────────────────────────────────

procedure TestGauge;
var
  G:   TPrometheusGauge;
  Exp: string;
begin
  Writeln;
  Writeln('--- Test 2: Gauge ---');

  G := TPrometheusGauge.Create('temperature_celsius', 'Current temperature');
  try
    Chk('Value before SetTo = 0', G.Value = 0);

    G.SetTo(23.5);
    Chk('SetTo(23.5) → 23.5', G.Value = 23.5);

    G.IncBy(1.5);
    Chk('IncBy(1.5) → 25', G.Value = 25);

    G.DecBy(30);
    Chk('DecBy(30) → -5', G.Value = -5);

    G.SetTo(L('sensor', 'A'), 100);
    G.SetTo(L('sensor', 'B'), 200);
    Chk('Sensor A = 100', G.Value(L('sensor', 'A')) = 100);
    Chk('Sensor B = 200', G.Value(L('sensor', 'B')) = 200);
    Chk('Unlabeled still -5', G.Value = -5);

    Exp := G.Expose;
    Chk('Expose: # TYPE gauge',       Exp.Contains('# TYPE temperature_celsius gauge'));
    Chk('Expose: negative value',     Exp.Contains('temperature_celsius -5'));
    Chk('Expose: labeled sensor A',   Exp.Contains('temperature_celsius{sensor="A"} 100'));
  finally
    G.Free;
  end;
end;

// ── Test 3: Histogram ─────────────────────────────────────────────────────────

procedure TestHistogram;
var
  H:   TPrometheusHistogram;
  LB:  TArray<Double>;
  EB:  TArray<Double>;
  Exp: string;
begin
  Writeln;
  Writeln('--- Test 3: Histogram ---');

  // Bucket factory tests (no observations needed)
  LB := TPrometheusHistogram.LinearBuckets(1, 1, 3);
  Chk('LinearBuckets(1,1,3) count = 3',    Length(LB) = 3);
  Chk('LinearBuckets: [0]=1, [1]=2, [2]=3',
      (LB[0] = 1) and (LB[1] = 2) and (LB[2] = 3));

  EB := TPrometheusHistogram.ExponentialBuckets(1, 2, 4);
  Chk('ExponentialBuckets(1,2,4) count = 4',  Length(EB) = 4);
  Chk('ExponentialBuckets: [0]=1,[1]=2,[2]=4,[3]=8',
      (EB[0] = 1) and (EB[1] = 2) and (EB[2] = 4) and (EB[3] = 8));

  Chk('DefaultBuckets count = 11',
      Length(TPrometheusHistogram.DefaultBuckets) = 11);

  // Observation and exposition tests
  // Buckets: [0.1, 0.5, 1.0, 5.0]
  H := TPrometheusHistogram.Create('req_latency', 'Request latency',
       TArray<Double>.Create(0.1, 0.5, 1.0, 5.0));
  try
    // Observe: 0.05 (≤0.1), 0.3 (≤0.5), 0.8 (≤1.0), 6.0 (>all → +Inf only)
    H.Observe(0.05);
    H.Observe(0.3);
    H.Observe(0.8);
    H.Observe(6.0);

    // After 4 observations:
    //   le=0.1  → 1 (just 0.05)
    //   le=0.5  → 2 (0.05, 0.3)
    //   le=1.0  → 3 (0.05, 0.3, 0.8)
    //   le=5.0  → 3
    //   +Inf    → 4 (all)
    //   Sum     = 0.05 + 0.3 + 0.8 + 6.0 = 7.15
    //   Count   = 4

    Exp := H.Expose;
    Chk('Histogram: # TYPE histogram',          Exp.Contains('# TYPE req_latency histogram'));
    Chk('Histogram: le=0.1 = 1',                Exp.Contains('_bucket{le="0.1"} 1'));
    Chk('Histogram: le=0.5 = 2',                Exp.Contains('_bucket{le="0.5"} 2'));
    Chk('Histogram: le=1 = 3',                  Exp.Contains('_bucket{le="1"} 3'));
    Chk('Histogram: le=5 = 3',                  Exp.Contains('_bucket{le="5"} 3'));
    Chk('Histogram: +Inf = 4',                  Exp.Contains('_bucket{le="+Inf"} 4'));
    Chk('Histogram: _sum line present',         Exp.Contains('req_latency_sum '));
    Chk('Histogram: _count = 4',                Exp.Contains('req_latency_count 4'));
    Chk('Histogram: sum ≈ 7.15',
        Exp.Contains('req_latency_sum 7.15'));
  finally
    H.Free;
  end;
end;

// ── Test 4: Registry ──────────────────────────────────────────────────────────

procedure TestRegistry;
var
  R:    TPrometheusRegistry;
  C:    TPrometheusCounter;
  G:    TPrometheusGauge;
  Exp:  string;
begin
  Writeln;
  Writeln('--- Test 4: Registry ---');

  R := TPrometheusRegistry.Create;
  try
    C := TPrometheusCounter.Create('rpc_calls_total', 'RPC call count');
    G := TPrometheusGauge.Create('queue_depth', 'Queue depth');

    R.Register(C);
    R.Register(G);

    C.IncBy(10);
    G.SetTo(5);

    Exp := R.Expose;
    Chk('Registry: counter name in Expose',     Exp.Contains('rpc_calls_total'));
    Chk('Registry: gauge name in Expose',       Exp.Contains('queue_depth'));
    Chk('Registry: counter HELP line',          Exp.Contains('# HELP rpc_calls_total'));
    Chk('Registry: gauge TYPE line',            Exp.Contains('# TYPE queue_depth gauge'));
    Chk('Registry: counter value = 10',         Exp.Contains('rpc_calls_total 10'));
    Chk('Registry: gauge value = 5',            Exp.Contains('queue_depth 5'));
  finally
    R.Free;   // also frees C and G (registry owns them)
  end;
end;

// ── Test 5: Exporter ──────────────────────────────────────────────────────────

procedure TestExporter;
var
  Reg:     TPrometheusRegistry;
  Exp:     TPrometheusExporter;
  C:       TPrometheusCounter;
  HTTP:    TIdHTTP;
  LBody:   string;
  LCode:   Integer;
begin
  Writeln;
  Writeln('--- Test 5: Exporter ---');

  Reg := TPrometheusRegistry.Create;
  C   := TPrometheusCounter.Create('test_counter', 'Demo counter');
  Reg.Register(C);
  C.IncBy(42);

  Exp := TPrometheusExporter.Create(Reg);
  try
    Exp.Start(PROM_PORT);
    Chk('Exporter started on port ' + IntToStr(PROM_PORT), True);

    HTTP := TIdHTTP.Create(nil);
    try
      // GET /metrics
      LBody := HTTP.Get('http://127.0.0.1:' + IntToStr(PROM_PORT) + '/metrics');
      Chk('GET /metrics: response code 200',         HTTP.ResponseCode = 200);
      Chk('GET /metrics: body has metric name',      LBody.Contains('test_counter'));
      Chk('GET /metrics: body has value 42',         LBody.Contains('test_counter 42'));
      Chk('GET /metrics: Content-Type = text/plain', HTTP.Response.ContentType.Contains('text/plain'));

      // GET /other should return 404
      LCode := 0;
      try
        HTTP.Get('http://127.0.0.1:' + IntToStr(PROM_PORT) + '/other');
      except
        on E: EIdHTTPProtocolException do LCode := E.ErrorCode;
      end;
      Chk('GET /other: raises 404', LCode = 404);

    finally
      HTTP.Free;
    end;

    Exp.Stop;
    Chk('Exporter stopped', True);

  finally
    Exp.Free;
    Reg.Free;   // frees C
  end;
end;

// ─────────────────────────────────────────────────────────────────────────────

begin
  GPass := 0; GFail := 0;
  Writeln('=== Prometheus Exporter Test ===');
  Writeln;

  TestCounter;
  TestGauge;
  TestHistogram;
  TestRegistry;
  TestExporter;

  Writeln;
  Writeln(Format('Results: %d passed, %d failed', [GPass, GFail]));

  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
