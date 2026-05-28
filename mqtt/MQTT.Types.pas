unit MQTT.Types;

interface

uses
  System.SysUtils, System.Classes;

const
  MQTT_DEFAULT_PORT = 1883;
  MQTT_TLS_PORT     = 8883;
  MQTT_MAX_PACKET   = 268435455; // 256 MB

  // CONNACK return codes (3.1.1)
  MQTT_CONNACK_ACCEPTED            = $00;
  MQTT_CONNACK_BAD_PROTOCOL        = $01;
  MQTT_CONNACK_ID_REJECTED         = $02;
  MQTT_CONNACK_SERVER_UNAVAILABLE  = $03;
  MQTT_CONNACK_BAD_CREDENTIALS     = $04;
  MQTT_CONNACK_NOT_AUTHORIZED      = $05;

  // Reason codes (5.0, also used for 3.1.1 mapped values)
  MQTT_RC_SUCCESS                  = $00;
  MQTT_RC_NORMAL_DISCONNECT        = $00;
  MQTT_RC_GRANTED_QOS0             = $00;
  MQTT_RC_GRANTED_QOS1             = $01;
  MQTT_RC_GRANTED_QOS2             = $02;
  MQTT_RC_NO_MATCHING_SUBSCRIBERS  = $10;
  MQTT_RC_UNSPECIFIED_ERROR        = $80;
  MQTT_RC_MALFORMED_PACKET         = $81;
  MQTT_RC_PROTOCOL_ERROR           = $82;
  MQTT_RC_UNSUPPORTED_PROTOCOL     = $84;
  MQTT_RC_CLIENT_ID_INVALID        = $85;
  MQTT_RC_BAD_CREDENTIALS          = $86;
  MQTT_RC_NOT_AUTHORIZED           = $87;
  MQTT_RC_SERVER_UNAVAILABLE       = $88;
  MQTT_RC_KEEPALIVE_TIMEOUT        = $8D;
  MQTT_RC_SESSION_TAKEN_OVER       = $8E;
  MQTT_RC_TOPIC_NAME_INVALID       = $90;
  MQTT_RC_RECEIVE_MAX_EXCEEDED     = $93;
  MQTT_RC_RETAIN_NOT_SUPPORTED     = $9A;
  MQTT_RC_QOS_NOT_SUPPORTED        = $9B;
  MQTT_RC_TOPIC_ALIAS_INVALID      = $94;

type
  TMQTTVersion = (mqttv311, mqttv50);

  TMQTTQoS = (qos0 = 0, qos1 = 1, qos2 = 2);

  TMQTTPacketType = (
    ptReserved0   = 0,
    ptConnect     = 1,
    ptConnack     = 2,
    ptPublish     = 3,
    ptPuback      = 4,
    ptPubrec      = 5,
    ptPubrel      = 6,
    ptPubcomp     = 7,
    ptSubscribe   = 8,
    ptSuback      = 9,
    ptUnsubscribe = 10,
    ptUnsuback    = 11,
    ptPingreq     = 12,
    ptPingresp    = 13,
    ptDisconnect  = 14,
    ptAuth        = 15
  );

  TMQTTPropertyID = (
    propPayloadFormatIndicator          = $01,
    propMessageExpiryInterval           = $02,
    propContentType                     = $03,
    propResponseTopic                   = $08,
    propCorrelationData                 = $09,
    propSubscriptionIdentifier          = $0B,
    propSessionExpiryInterval           = $11,
    propAssignedClientIdentifier        = $12,
    propServerKeepAlive                 = $13,
    propAuthenticationMethod            = $15,
    propAuthenticationData              = $16,
    propRequestProblemInformation       = $17,
    propWillDelayInterval               = $18,
    propRequestResponseInformation      = $19,
    propResponseInformation             = $1A,
    propServerReference                 = $1C,
    propReasonString                    = $1F,
    propReceiveMaximum                  = $21,
    propTopicAliasMaximum               = $22,
    propTopicAlias                      = $23,
    propMaximumQoS                      = $24,
    propRetainAvailable                 = $25,
    propUserProperty                    = $26,
    propMaximumPacketSize               = $27,
    propWildcardSubAvailable            = $28,
    propSubIdentifierAvailable          = $29,
    propSharedSubAvailable              = $2A
  );

  TMQTTReasonCode = Byte;

  TMQTTUserProperty = record
    Key:   string;
    Value: string;
  end;

  TMQTTPropertyFlags = set of TMQTTPropertyID;

  TMQTTProperties = record
    Flags:                      TMQTTPropertyFlags;
    PayloadFormatIndicator:     Byte;
    MessageExpiryInterval:      Cardinal;
    ContentType:                string;
    ResponseTopic:              string;
    CorrelationData:            TBytes;
    SubscriptionIdentifier:     Cardinal;
    SessionExpiryInterval:      Cardinal;
    AssignedClientIdentifier:   string;
    ServerKeepAlive:            Word;
    AuthenticationMethod:       string;
    AuthenticationData:         TBytes;
    RequestProblemInformation:  Byte;
    WillDelayInterval:          Cardinal;
    RequestResponseInformation: Byte;
    ResponseInformation:        string;
    ServerReference:            string;
    ReasonString:               string;
    ReceiveMaximum:             Word;
    TopicAliasMaximum:          Word;
    TopicAlias:                 Word;
    MaximumQoS:                 Byte;
    RetainAvailable:            Byte;
    MaximumPacketSize:          Cardinal;
    WildcardSubAvailable:       Byte;
    SubIdentifierAvailable:     Byte;
    SharedSubAvailable:         Byte;
    UserProperties:             TArray<TMQTTUserProperty>;
    procedure Clear;
    function  Has(AProp: TMQTTPropertyID): Boolean; inline;
    procedure Mark(AProp: TMQTTPropertyID); inline;
  end;

  TMQTTWill = record
    Topic:      string;
    Payload:    TBytes;
    QoS:        TMQTTQoS;
    Retain:     Boolean;
    Properties: TMQTTProperties;
  end;

  // Full subscription record — includes MQTT 5.0 options
  TMQTTSubscription = record
    Topic:             string;
    QoS:               TMQTTQoS;
    NoLocal:           Boolean;   // MQTT 5.0: don't deliver to publisher
    RetainAsPublished: Boolean;   // MQTT 5.0: preserve retain flag on delivery
    RetainHandling:    Byte;      // 0=send retained, 1=only if new, 2=never
  end;

  TMQTTConnectOptions = record
    Version:     TMQTTVersion;
    ClientID:    string;
    Username:    string;
    Password:    TBytes;
    KeepAlive:   Word;
    CleanStart:  Boolean;
    HasWill:     Boolean;
    HasUsername: Boolean;
    HasPassword: Boolean;
    Will:        TMQTTWill;
    Properties:  TMQTTProperties;
    procedure Clear;
  end;

  // Message pending delivery to an offline or flow-controlled subscriber
  TMQTTInflightState = (ifsPublished, ifsPubrec);

  TMQTTPendingMsg = record
    Topic:     string;
    Payload:   TBytes;
    QoS:       TMQTTQoS;
    Retain:    Boolean;
    PacketID:  Word;
    DupCount:  Integer;
    Timestamp: TDateTime;
  end;

  // TLS configuration passed to Start / Connect
  TMQTTTLSConfig = record
    Enabled:    Boolean;
    Port:       Integer;      // 0 = use MQTT_TLS_PORT
    CertFile:   string;       // PEM certificate
    KeyFile:    string;       // PEM private key
    RootFile:   string;       // CA/root cert (for verification)
    Password:   string;       // private key password
    VerifyPeer: Boolean;      // verify client cert (server) / server cert (client)
    class function Disabled: TMQTTTLSConfig; static;
    class function Server(const ACert, AKey: string;
                          APort: Integer = MQTT_TLS_PORT): TMQTTTLSConfig; static;
    class function Client(const ACert, AKey: string;
                          AVerify: Boolean = True): TMQTTTLSConfig; static;
  end;

  EMQTTException       = class(Exception);
  EMQTTProtocolError   = class(EMQTTException);
  EMQTTConnectionError = class(EMQTTException);

implementation

{ TMQTTProperties }

procedure TMQTTProperties.Clear;
begin
  Self := Default(TMQTTProperties);
end;

function TMQTTProperties.Has(AProp: TMQTTPropertyID): Boolean;
begin
  Result := AProp in Flags;
end;

procedure TMQTTProperties.Mark(AProp: TMQTTPropertyID);
begin
  Include(Flags, AProp);
end;

{ TMQTTConnectOptions }

procedure TMQTTConnectOptions.Clear;
begin
  Self := Default(TMQTTConnectOptions);
  KeepAlive  := 60;
  CleanStart := True;
  Version    := mqttv311;
end;

{ TMQTTTLSConfig }

class function TMQTTTLSConfig.Disabled: TMQTTTLSConfig;
begin
  Result := Default(TMQTTTLSConfig);
end;

class function TMQTTTLSConfig.Server(const ACert, AKey: string;
                                      APort: Integer): TMQTTTLSConfig;
begin
  Result          := Default(TMQTTTLSConfig);
  Result.Enabled  := True;
  Result.CertFile := ACert;
  Result.KeyFile  := AKey;
  Result.Port     := APort;
  Result.VerifyPeer := False;
end;

class function TMQTTTLSConfig.Client(const ACert, AKey: string;
                                      AVerify: Boolean): TMQTTTLSConfig;
begin
  Result            := Default(TMQTTTLSConfig);
  Result.Enabled    := True;
  Result.CertFile   := ACert;
  Result.KeyFile    := AKey;
  Result.VerifyPeer := AVerify;
end;

end.
