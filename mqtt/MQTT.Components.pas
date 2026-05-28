unit MQTT.Components;

{
  Design-time component wrappers for TMQTTClient and TMQTTBroker.
  Drop onto a form, set properties in Object Inspector, wire events.

  Events use "of object" so they appear in the IDE event editor.
  The internal TMQTTClient/TMQTTBroker instances use anonymous method adapters.
}

interface

uses
  System.SysUtils, System.Classes,
  MQTT.Types, MQTT.Client, MQTT.Broker;

type
  // "of object" event signatures for the Object Inspector
  TOnMQTTClientConnect    = procedure(Sender: TObject; ASessionPresent: Boolean) of object;
  TOnMQTTClientDisconnect = procedure(Sender: TObject; const AReason: string) of object;
  TOnMQTTClientMessage    = procedure(Sender: TObject; const ATopic: string;
                              const APayload: TBytes; AQoS: TMQTTQoS; ARetain: Boolean) of object;
  TOnMQTTClientPublished  = procedure(Sender: TObject; APacketID: Word) of object;
  TOnMQTTClientLog        = procedure(Sender: TObject; const AMsg: string) of object;

  TOnMQTTBrokerConnect    = procedure(Sender: TObject; const AClientID: string) of object;
  TOnMQTTBrokerDisconnect = procedure(Sender: TObject; const AClientID: string) of object;
  TOnMQTTBrokerMessage    = procedure(Sender: TObject; const AClientID, ATopic: string;
                              const APayload: TBytes; AQoS: TMQTTQoS) of object;
  TOnMQTTBrokerSubscribe  = procedure(Sender: TObject; const AClientID, ATopic: string;
                              AQoS: TMQTTQoS) of object;
  TOnMQTTBrokerLog        = procedure(Sender: TObject; const AMsg: string) of object;

  { TMQTTClientComponent }

  TMQTTClientComponent = class(TComponent)
  private
    FClient:           TMQTTClient;
    FHost:             string;
    FPort:             Integer;
    FClientID:         string;
    FKeepAlive:        Word;
    FAutoReconnect:    Boolean;
    FReconnectDelay:   Integer;
    FReconnectMaxDelay:Integer;
    FOnConnect:        TOnMQTTClientConnect;
    FOnDisconnect:     TOnMQTTClientDisconnect;
    FOnMessage:        TOnMQTTClientMessage;
    FOnPublished:      TOnMQTTClientPublished;
    FOnLog:            TOnMQTTClientLog;
    procedure WireCallbacks;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    procedure Connect;
    procedure Disconnect;
    function  Publish(const ATopic: string; const APayload: TBytes;
                      AQoS: TMQTTQoS = qos0; ARetain: Boolean = False): Word;
    function  PublishString(const ATopic, AMessage: string;
                            AQoS: TMQTTQoS = qos0; ARetain: Boolean = False): Word;
    function  Subscribe(const ATopics: array of string; AQoS: TMQTTQoS = qos0): Word;
    function  SubscribeEx(const ASubs: array of TMQTTSubscription): Word;

    property Client: TMQTTClient read FClient;
  published
    property Host:              string  read FHost              write FHost;
    property Port:              Integer read FPort              write FPort             default 1883;
    property ClientID:          string  read FClientID          write FClientID;
    property KeepAlive:         Word    read FKeepAlive         write FKeepAlive        default 60;
    property AutoReconnect:     Boolean read FAutoReconnect     write FAutoReconnect    default False;
    property ReconnectDelay:    Integer read FReconnectDelay    write FReconnectDelay   default 3000;
    property ReconnectMaxDelay: Integer read FReconnectMaxDelay write FReconnectMaxDelay default 60000;
    property OnConnect:         TOnMQTTClientConnect    read FOnConnect    write FOnConnect;
    property OnDisconnect:      TOnMQTTClientDisconnect read FOnDisconnect write FOnDisconnect;
    property OnMessage:         TOnMQTTClientMessage    read FOnMessage    write FOnMessage;
    property OnPublished:       TOnMQTTClientPublished  read FOnPublished  write FOnPublished;
    property OnLog:             TOnMQTTClientLog        read FOnLog        write FOnLog;
  end;

  { TMQTTBrokerComponent }

  TMQTTBrokerComponent = class(TComponent)
  private
    FBroker:       TMQTTBroker;
    FPort:         Integer;
    FActive:       Boolean;
    FOnConnect:    TOnMQTTBrokerConnect;
    FOnDisconnect: TOnMQTTBrokerDisconnect;
    FOnMessage:    TOnMQTTBrokerMessage;
    FOnSubscribe:  TOnMQTTBrokerSubscribe;
    FOnLog:        TOnMQTTBrokerLog;
    procedure SetActive(AValue: Boolean);
    procedure WireCallbacks;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    procedure Start;
    procedure Stop;

    property Broker: TMQTTBroker read FBroker;
  published
    property Port:         Integer read FPort   write FPort   default 1883;
    property Active:       Boolean read FActive write SetActive default False;
    property OnConnect:    TOnMQTTBrokerConnect    read FOnConnect    write FOnConnect;
    property OnDisconnect: TOnMQTTBrokerDisconnect read FOnDisconnect write FOnDisconnect;
    property OnMessage:    TOnMQTTBrokerMessage    read FOnMessage    write FOnMessage;
    property OnSubscribe:  TOnMQTTBrokerSubscribe  read FOnSubscribe  write FOnSubscribe;
    property OnLog:        TOnMQTTBrokerLog        read FOnLog        write FOnLog;
  end;

implementation

{ TMQTTClientComponent }

constructor TMQTTClientComponent.Create(AOwner: TComponent);
begin
  inherited;
  FClient            := TMQTTClient.Create;
  FPort              := 1883;
  FKeepAlive         := 60;
  FAutoReconnect     := False;
  FReconnectDelay    := 3000;
  FReconnectMaxDelay := 60000;
  WireCallbacks;
end;

destructor TMQTTClientComponent.Destroy;
begin
  FClient.Free;
  inherited;
end;

procedure TMQTTClientComponent.WireCallbacks;
begin
  FClient.OnConnect := procedure(ASessionPresent: Boolean)
    begin
      if Assigned(FOnConnect) then FOnConnect(Self, ASessionPresent);
    end;
  FClient.OnDisconnect := procedure(const AReason: string)
    begin
      if Assigned(FOnDisconnect) then FOnDisconnect(Self, AReason);
    end;
  FClient.OnMessage := procedure(const ATopic: string; const APayload: TBytes;
                                  AQoS: TMQTTQoS; ARetain: Boolean)
    begin
      if Assigned(FOnMessage) then FOnMessage(Self, ATopic, APayload, AQoS, ARetain);
    end;
  FClient.OnPublished := procedure(APacketID: Word)
    begin
      if Assigned(FOnPublished) then FOnPublished(Self, APacketID);
    end;
  FClient.OnLog := procedure(const AMsg: string)
    begin
      if Assigned(FOnLog) then FOnLog(Self, AMsg);
    end;
end;

procedure TMQTTClientComponent.Connect;
var
  LOptions: TMQTTConnectOptions;
  LCID:     string;
begin
  LCID := FClientID;
  if LCID = '' then
    LCID := 'delphi-' + IntToStr(Random(90000) + 10000);
  LOptions.Clear;
  LOptions.ClientID   := LCID;
  LOptions.KeepAlive  := FKeepAlive;
  LOptions.CleanStart := True;
  FClient.AutoReconnect     := FAutoReconnect;
  FClient.ReconnectDelay    := FReconnectDelay;
  FClient.ReconnectMaxDelay := FReconnectMaxDelay;
  FClient.Connect(FHost, FPort, LOptions);
end;

procedure TMQTTClientComponent.Disconnect;
begin
  FClient.Disconnect;
end;

function TMQTTClientComponent.Publish(const ATopic: string; const APayload: TBytes;
                                       AQoS: TMQTTQoS; ARetain: Boolean): Word;
begin
  Result := FClient.Publish(ATopic, APayload, AQoS, ARetain);
end;

function TMQTTClientComponent.PublishString(const ATopic, AMessage: string;
                                             AQoS: TMQTTQoS; ARetain: Boolean): Word;
begin
  Result := FClient.PublishString(ATopic, AMessage, AQoS, ARetain);
end;

function TMQTTClientComponent.Subscribe(const ATopics: array of string; AQoS: TMQTTQoS): Word;
begin
  Result := FClient.Subscribe(ATopics, AQoS);
end;

function TMQTTClientComponent.SubscribeEx(const ASubs: array of TMQTTSubscription): Word;
begin
  Result := FClient.SubscribeEx(ASubs);
end;

{ TMQTTBrokerComponent }

constructor TMQTTBrokerComponent.Create(AOwner: TComponent);
begin
  inherited;
  FBroker := TMQTTBroker.Create;
  FPort   := 1883;
  FActive := False;
  WireCallbacks;
end;

destructor TMQTTBrokerComponent.Destroy;
begin
  if FActive then
    FBroker.Stop;
  FBroker.Free;
  inherited;
end;

procedure TMQTTBrokerComponent.WireCallbacks;
begin
  FBroker.OnConnect := procedure(const AClientID: string)
    begin
      if Assigned(FOnConnect) then FOnConnect(Self, AClientID);
    end;
  FBroker.OnDisconnect := procedure(const AClientID: string)
    begin
      if Assigned(FOnDisconnect) then FOnDisconnect(Self, AClientID);
    end;
  FBroker.OnMessage := procedure(const AClientID, ATopic: string;
                                  const APayload: TBytes; AQoS: TMQTTQoS)
    begin
      if Assigned(FOnMessage) then FOnMessage(Self, AClientID, ATopic, APayload, AQoS);
    end;
  FBroker.OnSubscribe := procedure(const AClientID, ATopic: string; AQoS: TMQTTQoS)
    begin
      if Assigned(FOnSubscribe) then FOnSubscribe(Self, AClientID, ATopic, AQoS);
    end;
  FBroker.OnLog := procedure(const AMsg: string)
    begin
      if Assigned(FOnLog) then FOnLog(Self, AMsg);
    end;
end;

procedure TMQTTBrokerComponent.SetActive(AValue: Boolean);
begin
  if FActive = AValue then Exit;
  FActive := AValue;
  if not (csDesigning in ComponentState) then
  begin
    if AValue then Start else Stop;
  end;
end;

procedure TMQTTBrokerComponent.Start;
begin
  FBroker.Start(FPort);
  FActive := True;
end;

procedure TMQTTBrokerComponent.Stop;
begin
  FBroker.Stop;
  FActive := False;
end;

end.
