program MQTTDemoFMX;

uses
  System.StartUpCopy,
  FMX.Forms,
  FMainMobile  in 'FMainMobile.pas'  {FormMain},
  MQTT.Types   in 'MQTT.Types.pas',
  MQTT.Packets in 'MQTT.Packets.pas',
  MQTT.Client  in 'MQTT.Client.pas';

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TFormMain, FormMain);
  Application.Run;
end.
