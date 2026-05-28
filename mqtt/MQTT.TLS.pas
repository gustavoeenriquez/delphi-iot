unit MQTT.TLS;

{
  TLS support for MQTT broker and client via TaurusTLS (OpenSSL 3.x binding).

  To enable: add MQTT_TLS to the project's conditional defines.
  Requires TaurusTLS installed: https://github.com/TaurusTLS-Developers/TaurusTLS

  Usage:
    // Broker with TLS:
    LBroker := TMQTTBroker.Create;
    MQTT.TLS.ApplyTLSToServer(LBroker.Server, TMQTTTLSConfig.Server('cert.pem', 'key.pem'));
    LBroker.Start(MQTT_TLS_PORT);

    // Client with TLS:
    LClient := TMQTTClient.Create;
    MQTT.TLS.ApplyTLSToClient(LClient.TCPClient, TMQTTTLSConfig.Client('', '', True));
    LClient.Connect(host, MQTT_TLS_PORT, opts);
}

interface

uses
  System.SysUtils,
  IdTCPServer, IdTCPClient,
  MQTT.Types;

{$IFDEF MQTT_TLS}
uses
  TaurusTLS,
  TaurusTLSExceptionHandlers,
  TaurusTLSHeaders_ossl_typ;
{$ENDIF}

// Configures TaurusTLS IO handler on a TIdTCPServer.
// Call before Start. No-op when MQTT_TLS is not defined or ATLS.Enabled = False.
procedure ApplyTLSToServer(AServer: TIdTCPServer; const ATLS: TMQTTTLSConfig);

// Configures TaurusTLS IO handler on a TIdTCPClient.
// Call before Connect. No-op when MQTT_TLS is not defined or ATLS.Enabled = False.
procedure ApplyTLSToClient(AClient: TIdTCPClient; const ATLS: TMQTTTLSConfig);

implementation

{$IFDEF MQTT_TLS}
uses
  TaurusTLSIOHandlerSocket,
  TaurusTLSServerIOHandler,
  IdSSL;
{$ENDIF}

procedure ApplyTLSToServer(AServer: TIdTCPServer; const ATLS: TMQTTTLSConfig);
{$IFDEF MQTT_TLS}
var
  LHandler: TTaurusTLSServerIOHandler;
{$ENDIF}
begin
{$IFDEF MQTT_TLS}
  if not ATLS.Enabled then Exit;

  LHandler := TTaurusTLSServerIOHandler.Create(AServer);
  LHandler.SSLOptions.CertFile     := ATLS.CertFile;
  LHandler.SSLOptions.KeyFile      := ATLS.KeyFile;
  LHandler.SSLOptions.RootCertFile := ATLS.RootFile;
  LHandler.SSLOptions.Method       := sslvTLSv1_2;

  if ATLS.VerifyPeer then
    LHandler.SSLOptions.VerifyMode := [sslvrfPeer, sslvrfFailIfNoPeerCert]
  else
    LHandler.SSLOptions.VerifyMode := [];

  if ATLS.Password <> '' then
    LHandler.SSLOptions.KeyFile := ATLS.KeyFile; // password set via OnGetPassword event if needed

  AServer.IOHandler := LHandler;
{$ELSE}
  if ATLS.Enabled then
    raise EMQTTException.Create('TLS requested but MQTT_TLS conditional define is not set');
{$ENDIF}
end;

procedure ApplyTLSToClient(AClient: TIdTCPClient; const ATLS: TMQTTTLSConfig);
{$IFDEF MQTT_TLS}
var
  LHandler: TTaurusTLSIOHandlerSocket;
{$ENDIF}
begin
{$IFDEF MQTT_TLS}
  if not ATLS.Enabled then Exit;

  LHandler := TTaurusTLSIOHandlerSocket.Create(AClient);
  LHandler.SSLOptions.CertFile     := ATLS.CertFile;
  LHandler.SSLOptions.KeyFile      := ATLS.KeyFile;
  LHandler.SSLOptions.RootCertFile := ATLS.RootFile;
  LHandler.SSLOptions.Method       := sslvTLSv1_2;

  if ATLS.VerifyPeer then
    LHandler.SSLOptions.VerifyMode := [sslvrfPeer]
  else
    LHandler.SSLOptions.VerifyMode := [];

  AClient.IOHandler := LHandler;
{$ELSE}
  if ATLS.Enabled then
    raise EMQTTException.Create('TLS requested but MQTT_TLS conditional define is not set');
{$ENDIF}
end;

end.
