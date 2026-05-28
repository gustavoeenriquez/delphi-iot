unit MQTT.Register;

interface

procedure Register;

implementation

uses
  Classes,
  MQTT.Components;

procedure Register;
begin
  RegisterComponents('MQTT', [TMQTTClientComponent, TMQTTBrokerComponent]);
end;

end.
