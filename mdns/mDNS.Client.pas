unit mDNS.Client;

(*
  TmDNSResponder — advertises a service, answers PTR queries.
  TmDNSBrowser   — sends a DNS-SD PTR query, collects responses.

  Production: use MDNS_ADDR (224.0.0.251) and MDNS_PORT (5353).
  Testing:    use unicast (127.0.0.1) and a non-privileged port.
*)

interface

uses
  System.SysUtils,
  System.Diagnostics,
  System.SyncObjs,
  System.Generics.Collections,
  IdUDPServer,
  IdUDPClient,
  IdGlobal,
  IdSocketHandle,
  mDNS.Types;

type
  // ── Responder ──────────────────────────────────────────────────────────────

  TmDNSResponder = class
  public
    constructor Create(const AService: TServiceInfo);
    destructor  Destroy; override;

    procedure Start(APort: Integer = MDNS_PORT;
                    const ABindAddr: string = '0.0.0.0');
    procedure Stop;
  private
    FService: TServiceInfo;
    FServer:  TIdUDPServer;
    procedure OnUDPRead(AThread: TIdUDPListenerThread;
                        const AData: TIdBytes;
                        ABinding: TIdSocketHandle);
  end;

  // ── Browser ────────────────────────────────────────────────────────────────

  TmDNSBrowser = class
  public
    constructor Create;
    destructor  Destroy; override;

    // Returns services found within ATimeoutMs.
    // ATargetAddr = MDNS_ADDR for real mDNS, '127.0.0.1' for loopback tests.
    function Browse(const AServiceType: string;
                    ATimeoutMs: Integer = 1000;
                    const ATargetAddr: string = MDNS_ADDR;
                    ATargetPort: Integer = MDNS_PORT): TArray<TServiceInfo>;
  private
    FServer: TIdUDPServer;
    FFound:  TList<TServiceInfo>;
    FLock:   TCriticalSection;
    procedure OnUDPRead(AThread: TIdUDPListenerThread;
                        const AData: TIdBytes;
                        ABinding: TIdSocketHandle);
  end;

implementation

// ── TmDNSResponder ─────────────────────────────────────────────────────────

constructor TmDNSResponder.Create(const AService: TServiceInfo);
begin
  inherited Create;
  FService := AService;
  FServer  := TIdUDPServer.Create(nil);
  FServer.OnUDPRead     := OnUDPRead;
  FServer.ThreadedEvent := True;
end;

destructor TmDNSResponder.Destroy;
begin
  Stop;
  FServer.Free;
  inherited;
end;

procedure TmDNSResponder.Start(APort: Integer; const ABindAddr: string);
var LB: TIdSocketHandle;
begin
  FServer.Bindings.Clear;
  LB      := FServer.Bindings.Add;
  LB.IP   := ABindAddr;
  LB.Port := APort;
  FServer.Active := True;
end;

procedure TmDNSResponder.Stop;
begin
  if FServer.Active then FServer.Active := False;
end;

procedure TmDNSResponder.OnUDPRead(AThread: TIdUDPListenerThread;
  const AData: TIdBytes; ABinding: TIdSocketHandle);
var
  LBuf:    TBytes;
  LMsg:    TDNSMessage;
  LResp:   TBytes;
  LIdResp: TIdBytes;
  LSvcFull: string;
  LSender: TIdUDPClient;
  I: Integer;
begin
  SetLength(LBuf, Length(AData));
  if Length(AData) > 0 then Move(AData[0], LBuf[0], Length(AData));

  LMsg     := DecodeDNSMessage(LBuf);
  LSvcFull := FService.ServiceType + '.' + FService.Domain;

  for I := 0 to High(LMsg.Questions) do
    if (LMsg.Questions[I].QType = DNS_TYPE_PTR) and
       (LMsg.Questions[I].Name = LSvcFull) then begin
      LResp := BuildAnnounce(FService);
      SetLength(LIdResp, Length(LResp));
      Move(LResp[0], LIdResp[0], Length(LResp));
      // Reply via a fresh UDP client (avoid re-entering the server socket
      // from its own listener thread)
      LSender := TIdUDPClient.Create(nil);
      try
        LSender.Active := True;
        LSender.SendBuffer(ABinding.PeerIP, ABinding.PeerPort, LIdResp);
      finally
        LSender.Free;
      end;
      Break;
    end;
end;

// ── TmDNSBrowser ───────────────────────────────────────────────────────────

constructor TmDNSBrowser.Create;
begin
  inherited Create;
  FLock   := TCriticalSection.Create;
  FFound  := TList<TServiceInfo>.Create;
  FServer := TIdUDPServer.Create(nil);
  FServer.OnUDPRead     := OnUDPRead;
  FServer.ThreadedEvent := True;
end;

destructor TmDNSBrowser.Destroy;
begin
  if FServer.Active then FServer.Active := False;
  FServer.Free;
  FFound.Free;
  FLock.Free;
  inherited;
end;

procedure TmDNSBrowser.OnUDPRead(AThread: TIdUDPListenerThread;
  const AData: TIdBytes; ABinding: TIdSocketHandle);
var
  LBuf:  TBytes;
  LMsg:  TDNSMessage;
  LSvcs: TArray<TServiceInfo>;
  LSvc:  TServiceInfo;
begin
  SetLength(LBuf, Length(AData));
  if Length(AData) > 0 then Move(AData[0], LBuf[0], Length(AData));
  LMsg  := DecodeDNSMessage(LBuf);
  LSvcs := ParseServiceFromMsg(LMsg);
  FLock.Enter;
  try
    for LSvc in LSvcs do begin
      var LDup := False;
      for var R in FFound do
        if (R.InstanceName = LSvc.InstanceName) and
           (R.ServiceType  = LSvc.ServiceType) then begin LDup := True; Break; end;
      if not LDup then FFound.Add(LSvc);
    end;
  finally
    FLock.Leave;
  end;
end;

function TmDNSBrowser.Browse(const AServiceType: string;
  ATimeoutMs: Integer; const ATargetAddr: string;
  ATargetPort: Integer): TArray<TServiceInfo>;
var
  LQuery: TBytes;
  LIdQ:   TIdBytes;
  LWatch: TStopwatch;
  LB:     TIdSocketHandle;
begin
  FLock.Enter; try FFound.Clear; finally FLock.Leave; end;

  // Bind to OS-assigned ephemeral port
  FServer.Bindings.Clear;
  LB      := FServer.Bindings.Add;
  LB.IP   := '0.0.0.0';
  LB.Port := 0;
  FServer.Active := True;

  // Send the query FROM the browser's own socket so replies come back to it
  LQuery := BuildBrowseQuery(AServiceType);
  SetLength(LIdQ, Length(LQuery));
  if Length(LQuery) > 0 then Move(LQuery[0], LIdQ[0], Length(LQuery));
  FServer.SendBuffer(ATargetAddr, ATargetPort, LIdQ);

  // Collect responses until timeout
  LWatch := TStopwatch.StartNew;
  while LWatch.ElapsedMilliseconds < ATimeoutMs do
    Sleep(10);

  FServer.Active := False;

  FLock.Enter;
  try
    Result := FFound.ToArray;
  finally
    FLock.Leave;
  end;
end;

end.
