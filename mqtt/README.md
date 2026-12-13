# MQTT — Client and Broker for Delphi

MQTT 3.1.1 client and broker in pure Delphi, with two components for the palette
(`TMQTTClientComponent`, `TMQTTBrokerComponent`). The only dependency is Indy, which ships
with Delphi. Part of the [Delphi IoT Library Suite](../README.md).

**License: [MIT](LICENSE)**

- QoS 0, 1 and 2 with the full handshake and duplicate detection
- Wildcard subscriptions (`+`, `#`), retained messages, Last Will and Testament
- Persistent sessions and offline message queue; client auto-reconnect with backoff
- Broker and client in the same process (handy for tests and embedded brokers)
- VCL, FMX and console applications (no UI dependency)

---

## Installation

### Supported versions

| Delphi | Win32 | Win64 | Linux64 |
|---|:---:|:---:|:---:|
| 13 Florence | ✅ | ✅ | ✅ |
| 12 Athens | ✅ | ✅ | — |
| 11 Alexandria | ✅ | ✅ | — |

### From GetIt

Search for **Delphi IoT MQTT** in *Tools → GetIt Package Manager*. GetIt builds both packages,
installs the components in the **MQTT** palette page and adds the folder to the library path.

### Manually

1. Open `MQTTComponents.dproj` (runtime package, requires `rtl`, `IndySystem` and `IndyCore`)
   and build it for each platform you target.
2. Open `MQTTComponentsDsg.dproj` (design-time package), build it for Win32 and choose
   *Install*. The components appear in the **MQTT** page of the palette.
3. Add this folder to the library path of each platform.

To uninstall, remove the package in *Component → Install Packages*, remove the folder from the
library path and delete the `MQTTComponents*` `.bpl`/`.dcp` files.

---

## Quick start

### Components

Drop a `TMQTTClientComponent`, set `Host`, `Port` and `ClientID`, and handle `OnMessage`:

```pascal
procedure TForm1.FormCreate(Sender: TObject);
begin
  MQTTClientComponent1.Connect;
  MQTTClientComponent1.Subscribe(['sensors/+/temp'], qos1);
end;

procedure TForm1.MQTTClientComponent1Message(Sender: TObject; const ATopic: string;
  const APayload: TBytes; AQoS: TMQTTQoS; ARetain: Boolean);
begin
  // Called on the client's reader thread: queue UI work to the main thread
  var Text := TEncoding.UTF8.GetString(APayload);
  TThread.Queue(nil, procedure begin Memo1.Lines.Add(ATopic + ' = ' + Text) end);
end;
```

`TMQTTBrokerComponent` runs a broker inside your application: set `Port` and `Active := True`.

### Classes

```pascal
uses MQTT.Types, MQTT.Client, MQTT.Broker;

var Broker := TMQTTBroker.Create;
Broker.Start(1883);

var Client := TMQTTClient.Create;
Client.OnMessage :=
  procedure(const ATopic: string; const APayload: TBytes; AQoS: TMQTTQoS; ARetain: Boolean)
  begin
    WriteLn(ATopic, ' = ', TEncoding.UTF8.GetString(APayload));
  end;

var Opts: TMQTTConnectOptions;
Opts.Clear;
Opts.ClientID := 'my-device';
Opts.KeepAlive := 60;
Opts.CleanStart := True;
Client.Connect('127.0.0.1', 1883, Opts);

Client.Subscribe(['home/#'], qos1);
Client.PublishString('home/kitchen/light', 'on', qos1, {retain} True);
```

Events of `TMQTTClient`, `TMQTTBroker` and the components run on background threads.

---

## Files

| File | Description |
|------|-------------|
| `MQTT.Types.pas` | Protocol types and constants |
| `MQTT.Packets.pas` | Packet encode / decode |
| `MQTT.TopicTree.pas` | Wildcard topic matching (`+`, `#`) |
| `MQTT.SessionStore.pas` | Persistent session state |
| `MQTT.Client.pas` | TCP client with reconnect and offline queue |
| `MQTT.Broker.pas` | Broker (QoS 0/1/2, retained, LWT, sessions) |
| `MQTT.Components.pas` | `TMQTTClientComponent`, `TMQTTBrokerComponent` |
| `MQTT.Register.pas` | Palette registration (design-time package) |
| `MQTTComponents.dpk` / `.dproj` | Runtime package |
| `MQTTComponentsDsg.dpk` / `.dproj` | Design-time package |
| `Tests/MQTTLoopbackTest.dpr` | In-process test: broker + clients on loopback, 18 checks |

The demos in this folder (`MQTTDemo`, `MQTTDemoFMX`, console client and broker, Android client)
are not part of the packages.

## Tests

`Tests/MQTTLoopbackTest.dpr` needs no external broker: it starts the broker on a loopback port
and checks QoS 0/1/2 delivery, wildcards, retained messages, unsubscribe and both components.
Exit code 0 means every check passed.
