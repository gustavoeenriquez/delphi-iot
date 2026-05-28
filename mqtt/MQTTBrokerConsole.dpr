program MQTTBrokerConsole;

{$APPTYPE CONSOLE}
{$R *.res}

uses
  System.SysUtils,
  System.SyncObjs,
  MQTT.Types  in 'MQTT.Types.pas',
  MQTT.Packets in 'MQTT.Packets.pas',
  MQTT.TopicTree in 'MQTT.TopicTree.pas',
  MQTT.Broker in 'MQTT.Broker.pas';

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
  LBroker:     TMQTTBroker;
  LPort:       Integer;
  LTimeoutSec: Integer;  // >0: run for N seconds then exit; 0: wait for Enter

begin
  LPort       := 1883;
  LTimeoutSec := 0;
  if ParamCount >= 1 then LPort       := StrToIntDef(ParamStr(1), 1883);
  if ParamCount >= 2 then LTimeoutSec := StrToIntDef(ParamStr(2), 0);

  GConsoleLock := TCriticalSection.Create;
  LBroker      := TMQTTBroker.Create;
  try
    LBroker.OnLog := procedure(const AMsg: string)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) + AMsg);
      end;

    LBroker.OnConnect := procedure(const AClientID: string)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) + '[CONNECT]    ' + AClientID);
      end;

    LBroker.OnDisconnect := procedure(const AClientID: string)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) + '[DISCONNECT] ' + AClientID);
      end;

    LBroker.OnMessage := procedure(const AClientID, ATopic: string;
                                    const APayload: TBytes; AQoS: TMQTTQoS)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) +
                 Format('[PUB] %s -> %s (QoS %d): %s',
                        [AClientID, ATopic, Ord(AQoS),
                         TEncoding.UTF8.GetString(APayload)]));
      end;

    LBroker.OnSubscribe := procedure(const AClientID, ATopic: string; AQoS: TMQTTQoS)
      begin
        ConWrite(FormatDateTime('[hh:nn:ss] ', Now) +
                 Format('[SUB]  %s -> %s (QoS %d)', [AClientID, ATopic, Ord(AQoS)]));
      end;

    Writeln('==============================================');
    Writeln('  MQTT Broker Delphi  —  puerto ', LPort);
    Writeln('  Enter para detener');
    Writeln('==============================================');

    LBroker.Start(LPort);

    if LTimeoutSec > 0 then
      Sleep(LTimeoutSec * 1000)  // automated mode: run for N seconds
    else
      Readln;                     // interactive mode: wait for Enter

    Writeln('Deteniendo...');
    LBroker.Stop;
  finally
    LBroker.Free;
    GConsoleLock.Free;
  end;
end.
