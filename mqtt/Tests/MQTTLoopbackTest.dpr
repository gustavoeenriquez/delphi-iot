program MQTTLoopbackTest;

{
  In-process test of the MQTT broker and client: no external broker needed.
  Starts TMQTTBroker on a loopback port and checks QoS 0/1/2 delivery,
  wildcards (+ and #), retained messages, unsubscribe and the two components.
  Exit code 0 = all passed.
}

{$APPTYPE CONSOLE}

uses
  System.SysUtils, System.Classes, System.SyncObjs, System.Diagnostics, System.StrUtils,
  MQTT.Types, MQTT.Client, MQTT.Broker, MQTT.Components;

const
  PORT = 18831;

var
  GPassed, GFailed: Integer;
  GLock: TCriticalSection;

procedure Check(ACond: Boolean; const AName: string);
begin
  if ACond then
  begin
    Inc(GPassed);
    WriteLn('  [PASS] ', AName);
  end
  else
  begin
    Inc(GFailed);
    WriteLn('  [FAIL] ', AName);
  end;
end;

// Waits until AList has at least ACount lines (messages arrive on reader threads)
function WaitCount(AList: TStringList; ACount: Integer; ATimeoutMs: Integer = 3000): Boolean;
var
  SW: TStopwatch;
  N: Integer;
begin
  SW := TStopwatch.StartNew;
  repeat
    GLock.Enter;
    try
      N := AList.Count;
    finally
      GLock.Leave;
    end;
    if N >= ACount then
      Exit(True);
    CheckSynchronize(10);
    Sleep(10);
  until SW.ElapsedMilliseconds > ATimeoutMs;
  Result := False;
end;

function Has(AList: TStringList; const ALine: string): Boolean;
begin
  GLock.Enter;
  try
    Result := AList.IndexOf(ALine) >= 0;
  finally
    GLock.Leave;
  end;
end;

function NewClient(const AID: string; AInbox: TStringList): TMQTTClient;
var
  Opts: TMQTTConnectOptions;
begin
  Result := TMQTTClient.Create;
  Result.OnMessage :=
    procedure(const ATopic: string; const APayload: TBytes; AQoS: TMQTTQoS; ARetain: Boolean)
    begin
      GLock.Enter;
      try
        AInbox.Add(Format('%s=%s q%d%s', [ATopic, TEncoding.UTF8.GetString(APayload), Ord(AQoS),
          IfThen(ARetain, ' R', '')]));
      finally
        GLock.Leave;
      end;
    end;
  Opts.Clear;
  Opts.ClientID := AID;
  Opts.KeepAlive := 30;
  Opts.CleanStart := True;
  Result.Connect('127.0.0.1', PORT, Opts);
end;

type
  // Events of the components are "of object"
  TCompSink = class
    Inbox: TStringList;
    procedure OnMsg(Sender: TObject; const ATopic: string; const APayload: TBytes;
      AQoS: TMQTTQoS; ARetain: Boolean);
  end;

procedure TCompSink.OnMsg(Sender: TObject; const ATopic: string; const APayload: TBytes;
  AQoS: TMQTTQoS; ARetain: Boolean);
begin
  GLock.Enter;
  try
    Inbox.Add(ATopic + '=' + TEncoding.UTF8.GetString(APayload));
  finally
    GLock.Leave;
  end;
end;

procedure RunCoreTests;
var
  Broker: TMQTTBroker;
  Sub, Pub, Late: TMQTTClient;
  InSub, InPub, InLate: TStringList;
begin
  WriteLn('--- TMQTTBroker + TMQTTClient ---');
  InSub := TStringList.Create;
  InPub := TStringList.Create;
  InLate := TStringList.Create;
  Broker := TMQTTBroker.Create;
  Sub := nil; Pub := nil; Late := nil;
  try
    Broker.Start(PORT);
    Sub := NewClient('test-sub', InSub);
    Pub := NewClient('test-pub', InPub);
    Check(Sub.Connected and Pub.Connected, 'two clients connected');

    Sub.Subscribe(['test/#'], qos2);
    Sub.Subscribe(['sensor/+/temp'], qos1);
    Sleep(300);

    Pub.PublishString('test/a', 'zero', qos0);
    Pub.PublishString('test/b', 'one', qos1);
    Pub.PublishString('test/c/d', 'two', qos2);
    Check(WaitCount(InSub, 3), '3 messages received');
    Check(Has(InSub, 'test/a=zero q0'), 'QoS 0 delivered');
    Check(Has(InSub, 'test/b=one q1'), 'QoS 1 delivered');
    Check(Has(InSub, 'test/c/d=two q2'), 'QoS 2 delivered (# matches several levels)');

    Pub.PublishString('sensor/1/temp', '21.5', qos2);
    Pub.PublishString('sensor/1/hum', '40', qos0);
    Check(WaitCount(InSub, 4), '+ wildcard message received');
    Check(Has(InSub, 'sensor/1/temp=21.5 q1'), 'QoS downgraded to the subscription QoS');
    Sleep(300);
    Check(not Has(InSub, 'sensor/1/hum=40 q0'), '+ does not match another topic');

    Pub.PublishString('ret/x', 'kept', qos1, True);
    Sleep(300);
    Late := NewClient('test-late', InLate);
    Late.Subscribe(['ret/x'], qos1);
    Check(WaitCount(InLate, 1), 'retained message delivered to a late subscriber');
    Check(Has(InLate, 'ret/x=kept q1 R'), 'retained flag set');

    Sub.Unsubscribe(['test/#']);
    Sleep(300);
    GLock.Enter;
    try
      InSub.Clear;
    finally
      GLock.Leave;
    end;
    Pub.PublishString('test/after', 'nope', qos0);
    Sleep(500);
    Check(InSub.Count = 0, 'no delivery after unsubscribe');

    Pub.PublishString('test/self', 'echo', qos0);
    Sleep(300);
    Check(InPub.Count = 0, 'publisher does not receive what it did not subscribe');

    Sub.Disconnect;
    Pub.Disconnect;
    Late.Disconnect;
    Check(not Sub.Connected, 'client disconnected');
  finally
    Sub.Free;
    Pub.Free;
    Late.Free;
    Broker.Stop;
    Broker.Free;
    InSub.Free;
    InPub.Free;
    InLate.Free;
  end;
end;

procedure RunComponentTests;
var
  BrokerC: TMQTTBrokerComponent;
  ClientC: TMQTTClientComponent;
  Sink: TCompSink;
begin
  WriteLn('--- TMQTTBrokerComponent + TMQTTClientComponent ---');
  Sink := TCompSink.Create;
  Sink.Inbox := TStringList.Create;
  BrokerC := TMQTTBrokerComponent.Create(nil);
  ClientC := TMQTTClientComponent.Create(nil);
  try
    BrokerC.Port := PORT + 1;
    BrokerC.Active := True;
    Check(BrokerC.Active, 'broker component active');
    ClientC.Host := '127.0.0.1';
    ClientC.Port := PORT + 1;
    ClientC.ClientID := 'comp-client';
    ClientC.OnMessage := Sink.OnMsg;
    ClientC.Connect;
    Check(ClientC.Client.Connected, 'client component connected');
    ClientC.Subscribe(['comp/#'], qos1);
    Sleep(300);
    ClientC.PublishString('comp/hello', 'from component', qos1);
    Check(WaitCount(Sink.Inbox, 1), 'OnMessage (of object) fired');
    Check(Has(Sink.Inbox, 'comp/hello=from component'), 'component payload');
    ClientC.Disconnect;
    BrokerC.Active := False;
    Check(not BrokerC.Active, 'broker component stopped');
  finally
    ClientC.Free;
    BrokerC.Free;
    Sink.Inbox.Free;
    Sink.Free;
  end;
end;

begin
  GLock := TCriticalSection.Create;
  try
    try
      RunCoreTests;
      RunComponentTests;
    except
      on E: Exception do
      begin
        Inc(GFailed);
        WriteLn('  [FAIL] exception ', E.ClassName, ': ', E.Message);
      end;
    end;
    WriteLn;
    WriteLn(Format('=== Results: %d passed  /  %d failed ===', [GPassed, GFailed]));
  finally
    GLock.Free;
  end;
  if GFailed > 0 then
    ExitCode := 1;
end.
