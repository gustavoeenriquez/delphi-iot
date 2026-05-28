unit Prometheus.Exporter;

interface

uses
  System.SysUtils,
  Prometheus.Types,
  IdHTTPServer,
  IdCustomHTTPServer,
  IdContext;

type
  TPrometheusExporter = class
  private
    FServer:   TIdHTTPServer;
    FRegistry: TPrometheusRegistry;
    FOwnsReg:  Boolean;
    procedure OnGet(AContext: TIdContext;
                    ARequestInfo: TIdHTTPRequestInfo;
                    AResponseInfo: TIdHTTPResponseInfo);
  public
    constructor Create(ARegistry: TPrometheusRegistry; AOwnsRegistry: Boolean = False);
    destructor Destroy; override;
    procedure Start(APort: Integer = 9090);
    procedure Stop;
    property Registry: TPrometheusRegistry read FRegistry;
  end;

implementation

constructor TPrometheusExporter.Create(ARegistry: TPrometheusRegistry;
  AOwnsRegistry: Boolean);
begin
  inherited Create;
  FRegistry := ARegistry;
  FOwnsReg  := AOwnsRegistry;
  FServer   := TIdHTTPServer.Create(nil);
  FServer.OnCommandGet := OnGet;
end;

destructor TPrometheusExporter.Destroy;
begin
  Stop;
  FServer.Free;
  if FOwnsReg then FRegistry.Free;
  inherited;
end;

procedure TPrometheusExporter.OnGet(AContext: TIdContext;
  ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
begin
  if ARequestInfo.Document = '/metrics' then
  begin
    AResponseInfo.ResponseNo  := 200;
    AResponseInfo.ContentType := 'text/plain; version=0.0.4; charset=utf-8';
    AResponseInfo.ContentText := FRegistry.Expose;
  end
  else
  begin
    AResponseInfo.ResponseNo  := 404;
    AResponseInfo.ContentType := 'text/plain';
    AResponseInfo.ContentText := 'Not Found';
  end;
end;

procedure TPrometheusExporter.Start(APort: Integer);
begin
  FServer.DefaultPort := APort;
  FServer.Active      := True;
end;

procedure TPrometheusExporter.Stop;
begin
  if FServer.Active then FServer.Active := False;
end;

end.
