program MQTTClientAndroid;

{ Android/iOS: no console, no Writeln — library compilation check only }
{$IFNDEF CONSOLE}
  {$IFDEF MSWINDOWS}{$APPTYPE CONSOLE}{$ENDIF}
  {$IFDEF LINUX}{$APPTYPE CONSOLE}{$ENDIF}
{$ENDIF}

{$R *.res}

uses
  System.SysUtils,
  System.Classes,
  MQTT.Types   in 'MQTT.Types.pas',
  MQTT.Packets in 'MQTT.Packets.pas',
  MQTT.Client  in 'MQTT.Client.pas';

begin
  { Entry point intentionally empty — this project exists to verify
    that the MQTT client library units compile for mobile/desktop targets. }
end.
