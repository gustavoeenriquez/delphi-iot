unit InfluxDB.Client;

{
  InfluxDB HTTP write client.
  Supports InfluxDB 2.x (token auth) and 1.x (HTTP Basic auth).

  InfluxDB 2.x usage:
    Client := TInfluxDBClient.CreateV2('localhost', 8086, 'myorg', 'mybucket', 'mytoken');
    try
      Client.Write(
        TInfluxPoint.Create('cpu')
          .Tag('host', 'server01')
          .FieldFloat('usage', 0.75)
          .TimestampNow);
    finally
      Client.Free;
    end;

  InfluxDB 1.x usage:
    Client := TInfluxDBClient.CreateV1('localhost', 8086, 'mydb');
    try
      Client.Write(TInfluxPoint.Create('temp').FieldFloat('value', 23.5));
      // Batch write is more efficient for many points:
      Batch := TInfluxBatch.Create;
      try
        Batch.Add(TInfluxPoint.Create('temp').Tag('s','A').FieldFloat('value', 23.5));
        Batch.Add(TInfluxPoint.Create('temp').Tag('s','B').FieldFloat('value', 24.1));
        Client.WriteBatch(Batch);
      finally
        Batch.Free;
      end;
    finally
      Client.Free;
    end;

  Write and WriteBatch raise EInfluxHTTPError on non-2xx responses.
  Connection errors raise EInfluxError.
}

interface

uses
  System.SysUtils,
  System.Classes,
  IdHTTP,
  IdSSLOpenSSL,
  IdURI,
  InfluxDB.LineProtocol;

type
  TInfluxVersion = (ivV1, ivV2);

  EInfluxHTTPError = class(EInfluxError)
  private
    FStatusCode: Integer;
  public
    constructor Create(AStatusCode: Integer; const AMsg: string);
    property StatusCode: Integer read FStatusCode;
  end;

  TInfluxDBClient = class
  private
    FHTTP:     TIdHTTP;
    FSSL:      TIdSSLIOHandlerSocketOpenSSL;
    FHost:     string;
    FPort:     Integer;
    FUseHTTPS: Boolean;
    FVersion:  TInfluxVersion;
    FOrg:      string;
    FBucket:   string;
    FDatabase: string;

    procedure DoWrite(const ABody: string; APrecision: TInfluxPrecision);
  public
    // InfluxDB 2.x — Token authentication.
    constructor CreateV2(const AHost: string; APort: Integer;
                         const AOrg, ABucket, AToken: string;
                         AUseHTTPS: Boolean = False);
    // InfluxDB 1.x — optional HTTP Basic authentication.
    constructor CreateV1(const AHost: string; APort: Integer;
                         const ADatabase: string;
                         const AUsername: string = '';
                         const APassword: string = '';
                         AUseHTTPS: Boolean = False);
    destructor  Destroy; override;

    // Write a single point. Takes ownership — frees APoint after writing.
    procedure Write(APoint: TInfluxPoint;
                    APrecision: TInfluxPrecision = ipSeconds);

    // Write all points in a batch as a single HTTP request.
    // Does not free ABatch — caller retains ownership.
    procedure WriteBatch(ABatch: TInfluxBatch;
                         APrecision: TInfluxPrecision = ipSeconds);

    // Write a pre-built line protocol string.
    procedure WriteLine(const ALine: string;
                        APrecision: TInfluxPrecision = ipSeconds);

    // Returns the full write endpoint URL for inspection / testing.
    function WriteURL(APrecision: TInfluxPrecision = ipSeconds): string;
  end;

implementation

{ EInfluxHTTPError }

constructor EInfluxHTTPError.Create(AStatusCode: Integer; const AMsg: string);
begin
  inherited Create(AMsg);
  FStatusCode := AStatusCode;
end;

{ TInfluxDBClient }

constructor TInfluxDBClient.CreateV2(const AHost: string; APort: Integer;
                                      const AOrg, ABucket, AToken: string;
                                      AUseHTTPS: Boolean);
begin
  inherited Create;
  FHost     := AHost;
  FPort     := APort;
  FOrg      := AOrg;
  FBucket   := ABucket;
  FUseHTTPS := AUseHTTPS;
  FVersion  := ivV2;

  FHTTP := TIdHTTP.Create(nil);
  FHTTP.ConnectTimeout := 5000;
  FHTTP.ReadTimeout    := 10000;
  FHTTP.Request.ContentType := 'text/plain; charset=utf-8';
  FHTTP.Request.CustomHeaders.Values['Authorization'] := 'Token ' + AToken;

  if AUseHTTPS then
  begin
    FSSL := TIdSSLIOHandlerSocketOpenSSL.Create(nil);
    FHTTP.IOHandler := FSSL;
  end;
end;

constructor TInfluxDBClient.CreateV1(const AHost: string; APort: Integer;
                                      const ADatabase: string;
                                      const AUsername, APassword: string;
                                      AUseHTTPS: Boolean);
begin
  inherited Create;
  FHost     := AHost;
  FPort     := APort;
  FDatabase := ADatabase;
  FUseHTTPS := AUseHTTPS;
  FVersion  := ivV1;

  FHTTP := TIdHTTP.Create(nil);
  FHTTP.ConnectTimeout := 5000;
  FHTTP.ReadTimeout    := 10000;
  FHTTP.Request.ContentType := 'text/plain; charset=utf-8';

  if AUsername <> '' then
  begin
    FHTTP.Request.BasicAuthentication := True;
    FHTTP.Request.Username            := AUsername;
    FHTTP.Request.Password            := APassword;
  end;

  if AUseHTTPS then
  begin
    FSSL := TIdSSLIOHandlerSocketOpenSSL.Create(nil);
    FHTTP.IOHandler := FSSL;
  end;
end;

destructor TInfluxDBClient.Destroy;
begin
  FreeAndNil(FSSL);
  FreeAndNil(FHTTP);
  inherited;
end;

function TInfluxDBClient.WriteURL(APrecision: TInfluxPrecision): string;
var
  LScheme: string;
begin
  if FUseHTTPS then LScheme := 'https'
  else              LScheme := 'http';

  case FVersion of
    ivV2:
      Result := Format('%s://%s:%d/api/v2/write?org=%s&bucket=%s&precision=%s',
                       [LScheme, FHost, FPort,
                        TIdURI.PathEncode(FOrg),
                        TIdURI.PathEncode(FBucket),
                        InfluxPrecisionStr[APrecision]]);
    ivV1:
      Result := Format('%s://%s:%d/write?db=%s&precision=%s',
                       [LScheme, FHost, FPort,
                        TIdURI.PathEncode(FDatabase),
                        InfluxPrecisionStr[APrecision]]);
  end;
end;

procedure TInfluxDBClient.DoWrite(const ABody: string; APrecision: TInfluxPrecision);
var
  LStream: TStringStream;
begin
  LStream := TStringStream.Create(ABody, TEncoding.UTF8);
  try
    try
      FHTTP.Post(WriteURL(APrecision), LStream);
    except
      on E: EIdHTTPProtocolException do
        raise EInfluxHTTPError.Create(E.ErrorCode,
          Format('InfluxDB HTTP %d: %s', [E.ErrorCode, E.Message]));
      on E: EInfluxError do
        raise;
      on E: Exception do
        raise EInfluxError.CreateFmt('InfluxDB write failed: %s', [E.Message]);
    end;
  finally
    LStream.Free;
  end;
end;

procedure TInfluxDBClient.Write(APoint: TInfluxPoint; APrecision: TInfluxPrecision);
begin
  try
    DoWrite(APoint.Build, APrecision);
  finally
    APoint.Free;
  end;
end;

procedure TInfluxDBClient.WriteBatch(ABatch: TInfluxBatch; APrecision: TInfluxPrecision);
begin
  if ABatch.Count = 0 then Exit;
  DoWrite(ABatch.Build, APrecision);
end;

procedure TInfluxDBClient.WriteLine(const ALine: string; APrecision: TInfluxPrecision);
begin
  DoWrite(ALine, APrecision);
end;

end.
