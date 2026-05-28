program MQTTClientConsole;

{$APPTYPE CONSOLE}
{$R *.res}

uses
  System.SysUtils,
  System.Classes,
  System.StrUtils,
  System.SyncObjs,
  MQTT.Types   in 'MQTT.Types.pas',
  MQTT.Packets in 'MQTT.Packets.pas',
  MQTT.Client  in 'MQTT.Client.pas';

var
  GConsoleLock: TCriticalSection;

procedure ConWrite(const ALine: string);
begin
  GConsoleLock.Enter;
  try
    Writeln(ALine);
  finally
    GConsoleLock.Leave;
  end;
end;

var
  LClient:  TMQTTClient;
  LOptions: TMQTTConnectOptions;
  LHost:    string;
  LPort:    Integer;

begin
  LHost := '127.0.0.1';
  LPort := 1884;
  if ParamCount >= 1 then LHost := ParamStr(1);
  if ParamCount >= 2 then LPort := StrToIntDef(ParamStr(2), 1884);

  GConsoleLock := TCriticalSection.Create;
  LClient      := TMQTTClient.Create;
  try
    LClient.OnLog := procedure(const AMsg: string)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) + '[LOG] ' + AMsg);
      end;

    LClient.OnConnect := procedure(ASessionPresent: Boolean)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) +
                 '[CONNECT] OK  SessionPresent=' + BoolToStr(ASessionPresent, True));
      end;

    LClient.OnDisconnect := procedure(const AReason: string)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) + '[DISCONNECT] ' + AReason);
      end;

    LClient.OnMessage := procedure(const ATopic: string; const APayload: TBytes;
                                    AQoS: TMQTTQoS; ARetain: Boolean)
      begin
        var LTag := IfThen(ARetain, '[RETAINED]', '[MESSAGE] ');
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) +
                 Format('%s %s (QoS %d): %s',
                        [LTag, ATopic, Ord(AQoS), TEncoding.UTF8.GetString(APayload)]));
      end;

    LClient.OnPublished := procedure(APacketID: Word)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) +
                 Format('[PUBACK] PacketID=%d', [APacketID]));
      end;

    Writeln('==============================================');
    Writeln(Format('  MQTT Client Delphi  ->  %s:%d', [LHost, LPort]));
    Writeln('==============================================');

    LOptions.Clear;
    LOptions.ClientID  := 'delphi-console-' + IntToStr(Random(9000) + 1000);
    LOptions.KeepAlive := 60;
    LOptions.CleanStart := True;

    Writeln('Conectando...');
    LClient.Connect(LHost, LPort, LOptions);

    Writeln('Suscribiendo a test/#  y  delphi/# ...');
    LClient.Subscribe(['test/#', 'delphi/#'], qos1);
    Sleep(600);

    Writeln('');
    Writeln('--- Publicando QoS 0 ---');
    LClient.PublishString('delphi/qos0', 'Hola QoS 0 desde Delphi', qos0);
    Sleep(400);

    Writeln('--- Publicando QoS 1 ---');
    LClient.PublishString('delphi/qos1', 'Hola QoS 1 desde Delphi', qos1);
    Sleep(400);

    Writeln('--- Publicando QoS 2 ---');
    LClient.PublishString('delphi/qos2', 'Hola QoS 2 desde Delphi', qos2);
    Sleep(400);

    Writeln('--- Publicando retained ---');
    LClient.PublishString('delphi/status', 'online', qos1, True);
    Sleep(400);

    Writeln('--- Publicando en test/ (se lo reenviara a si mismo) ---');
    LClient.PublishString('test/desde-delphi', 'mensaje de ida y vuelta', qos0);
    Sleep(600);

    Writeln('');
    Writeln('Esperando 10s para recibir mensajes adicionales...');
    Sleep(10000);

    Writeln('Desconectando...');
    LClient.Disconnect;
    Writeln('OK.');
  except
    on E: Exception do
      Writeln('ERROR: ', E.Message);
  end;
  LClient.Free;
  GConsoleLock.Free;
end.
