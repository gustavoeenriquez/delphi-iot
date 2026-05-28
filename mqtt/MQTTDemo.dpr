program MQTTDemo;

uses
  Vcl.Forms,
  FMain in 'FMain.pas' {FrmMain},
  MQTT.Types in 'MQTT.Types.pas',
  MQTT.Packets in 'MQTT.Packets.pas',
  MQTT.TopicTree in 'MQTT.TopicTree.pas',
  MQTT.Broker in 'MQTT.Broker.pas',
  MQTT.Client in 'MQTT.Client.pas';

{$R *.res}

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TFrmMain, FrmMain);
  Application.Run;
end.
