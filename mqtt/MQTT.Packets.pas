unit MQTT.Packets;

interface

uses
  System.SysUtils, System.Classes,
  MQTT.Types;

type
  TMQTTPacket = class
  private
    FPacketType: TMQTTPacketType;
    FPacketID:   Word;
  public
    constructor Create(AType: TMQTTPacketType);
    procedure WriteTo(AStream: TStream); virtual; abstract;
    property PacketType: TMQTTPacketType read FPacketType;
    property PacketID:   Word            read FPacketID write FPacketID;
  end;

  TMQTTConnectPacket = class(TMQTTPacket)
  public
    Options: TMQTTConnectOptions;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTConnackPacket = class(TMQTTPacket)
  public
    Version:        TMQTTVersion;
    SessionPresent: Boolean;
    ReasonCode:     TMQTTReasonCode;
    Properties:     TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTPublishPacket = class(TMQTTPacket)
  public
    Version:   TMQTTVersion;
    Topic:     string;
    Payload:   TBytes;
    QoS:       TMQTTQoS;
    Retain:    Boolean;
    Duplicate: Boolean;
    Properties: TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  // PUBACK / PUBREC / PUBREL / PUBCOMP
  TMQTTAckPacket = class(TMQTTPacket)
  public
    Version:    TMQTTVersion;
    ReasonCode: TMQTTReasonCode;
    Properties: TMQTTProperties;
    constructor Create(AType: TMQTTPacketType; APacketID: Word);
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTSubscribePacket = class(TMQTTPacket)
  public
    Version:       TMQTTVersion;
    Subscriptions: TArray<TMQTTSubscription>;
    Properties:    TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTSubackPacket = class(TMQTTPacket)
  public
    Version:     TMQTTVersion;
    ReasonCodes: TArray<TMQTTReasonCode>;
    Properties:  TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTUnsubscribePacket = class(TMQTTPacket)
  public
    Version:    TMQTTVersion;
    Topics:     TArray<string>;
    Properties: TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTUnsubackPacket = class(TMQTTPacket)
  public
    Version:     TMQTTVersion;
    ReasonCodes: TArray<TMQTTReasonCode>;
    Properties:  TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTPingPacket = class(TMQTTPacket)
  public
    constructor Create(AType: TMQTTPacketType);
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTDisconnectPacket = class(TMQTTPacket)
  public
    Version:    TMQTTVersion;
    ReasonCode: TMQTTReasonCode;
    Properties: TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTAuthPacket = class(TMQTTPacket)
  public
    ReasonCode: TMQTTReasonCode;
    Properties: TMQTTProperties;
    constructor Create;
    procedure WriteTo(AStream: TStream); override;
  end;

  TMQTTCodec = class
  public
    // Primitive encoding
    class procedure WriteByte(AStream: TStream; AValue: Byte);
    class function  ReadByte(AStream: TStream): Byte;
    class procedure WriteWord(AStream: TStream; AValue: Word);
    class function  ReadWord(AStream: TStream): Word;
    class procedure WriteCardinal(AStream: TStream; AValue: Cardinal);
    class function  ReadCardinal(AStream: TStream): Cardinal;
    class procedure WriteVarInt(AStream: TStream; AValue: Cardinal);
    class function  ReadVarInt(AStream: TStream; out AValue: Cardinal): Boolean;
    // MQTT string: 2-byte len + UTF-8 bytes
    class procedure WriteString(AStream: TStream; const AValue: string);
    class function  ReadString(AStream: TStream): string;
    // MQTT binary: 2-byte len + raw bytes
    class procedure WriteBytes(AStream: TStream; const AValue: TBytes);
    class function  ReadBytes(AStream: TStream): TBytes;
    // Remaining length encoding
    class function  EncodeVarLen(ALength: Cardinal): TBytes;
    // Properties (MQTT 5.0)
    class procedure WriteProperties(AStream: TStream; const AProps: TMQTTProperties);
    class procedure ReadProperties(AStream: TStream; var AProps: TMQTTProperties);
    // Top-level packet I/O
    class function  ReadPacket(AStream: TStream; AVersion: TMQTTVersion): TMQTTPacket;
    class procedure WritePacket(AStream: TStream; APacket: TMQTTPacket);
  private
    class procedure ReadConnectBody(AStream: TStream; APacket: TMQTTConnectPacket);
    class procedure ReadConnackBody(AStream: TStream; APacket: TMQTTConnackPacket; ARemaining: Cardinal);
    class procedure ReadPublishBody(AStream: TStream; APacket: TMQTTPublishPacket; AFlags: Byte; ARemaining: Cardinal);
    class procedure ReadAckBody(AStream: TStream; APacket: TMQTTAckPacket; ARemaining: Cardinal);
    class procedure ReadSubscribeBody(AStream: TStream; APacket: TMQTTSubscribePacket; ARemaining: Cardinal);
    class procedure ReadSubackBody(AStream: TStream; APacket: TMQTTSubackPacket; ARemaining: Cardinal);
    class procedure ReadUnsubscribeBody(AStream: TStream; APacket: TMQTTUnsubscribePacket; ARemaining: Cardinal);
    class procedure ReadUnsubackBody(AStream: TStream; APacket: TMQTTUnsubackPacket; ARemaining: Cardinal);
    class procedure ReadDisconnectBody(AStream: TStream; APacket: TMQTTDisconnectPacket; ARemaining: Cardinal);
    class procedure ReadAuthBody(AStream: TStream; APacket: TMQTTAuthPacket; ARemaining: Cardinal);
  end;

implementation

{ TMQTTPacket }

constructor TMQTTPacket.Create(AType: TMQTTPacketType);
begin
  inherited Create;
  FPacketType := AType;
end;

{ TMQTTConnectPacket }

constructor TMQTTConnectPacket.Create;
begin
  inherited Create(ptConnect);
  Options.Clear;
end;

procedure TMQTTConnectPacket.WriteTo(AStream: TStream);
var
  LBody:    TBytesStream;
  LFlags:   Byte;
  LRL:      TBytes;
  LLevel:   Byte;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteString(LBody, 'MQTT');
    LLevel := 4;
    if Options.Version = mqttv50 then LLevel := 5;
    TMQTTCodec.WriteByte(LBody, LLevel);

    LFlags := 0;
    if Options.CleanStart  then LFlags := LFlags or $02;
    if Options.HasWill     then LFlags := LFlags or $04;
    if Options.HasWill then
    begin
      LFlags := LFlags or (Byte(Options.Will.QoS) shl 3);
      if Options.Will.Retain then LFlags := LFlags or $20;
    end;
    if Options.HasPassword then LFlags := LFlags or $40;
    if Options.HasUsername then LFlags := LFlags or $80;
    TMQTTCodec.WriteByte(LBody, LFlags);
    TMQTTCodec.WriteWord(LBody, Options.KeepAlive);

    if Options.Version = mqttv50 then
      TMQTTCodec.WriteProperties(LBody, Options.Properties);

    TMQTTCodec.WriteString(LBody, Options.ClientID);

    if Options.HasWill then
    begin
      if Options.Version = mqttv50 then
        TMQTTCodec.WriteProperties(LBody, Options.Will.Properties);
      TMQTTCodec.WriteString(LBody, Options.Will.Topic);
      TMQTTCodec.WriteBytes(LBody, Options.Will.Payload);
    end;

    if Options.HasUsername then
      TMQTTCodec.WriteString(LBody, Options.Username);
    if Options.HasPassword then
      TMQTTCodec.WriteBytes(LBody, Options.Password);

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, Byte(ptConnect) shl 4);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTConnackPacket }

constructor TMQTTConnackPacket.Create;
begin
  inherited Create(ptConnack);
  Version    := mqttv311;
  ReasonCode := MQTT_RC_SUCCESS;
end;

procedure TMQTTConnackPacket.WriteTo(AStream: TStream);
var
  LBody: TBytesStream;
  LRL:   TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteByte(LBody, Byte(Ord(SessionPresent)));
    TMQTTCodec.WriteByte(LBody, ReasonCode);
    if Version = mqttv50 then
      TMQTTCodec.WriteProperties(LBody, Properties);

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, Byte(ptConnack) shl 4);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTPublishPacket }

constructor TMQTTPublishPacket.Create;
begin
  inherited Create(ptPublish);
  Version := mqttv311;
end;

procedure TMQTTPublishPacket.WriteTo(AStream: TStream);
var
  LBody:  TBytesStream;
  LFirst: Byte;
  LRL:    TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteString(LBody, Topic);
    if QoS in [qos1, qos2] then
      TMQTTCodec.WriteWord(LBody, PacketID);
    if Version = mqttv50 then
      TMQTTCodec.WriteProperties(LBody, Properties);
    if Length(Payload) > 0 then
      LBody.Write(Payload[0], Length(Payload));

    LFirst := Byte(ptPublish) shl 4;
    if Duplicate then LFirst := LFirst or $08;
    LFirst := LFirst or (Byte(QoS) shl 1);
    if Retain    then LFirst := LFirst or $01;

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, LFirst);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTAckPacket }

constructor TMQTTAckPacket.Create(AType: TMQTTPacketType; APacketID: Word);
begin
  inherited Create(AType);
  PacketID   := APacketID;
  Version    := mqttv311;
  ReasonCode := MQTT_RC_SUCCESS;
end;

procedure TMQTTAckPacket.WriteTo(AStream: TStream);
var
  LBody:  TBytesStream;
  LFirst: Byte;
  LRL:    TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteWord(LBody, PacketID);
    if Version = mqttv50 then
    begin
      TMQTTCodec.WriteByte(LBody, ReasonCode);
      TMQTTCodec.WriteProperties(LBody, Properties);
    end;

    LFirst := Byte(PacketType) shl 4;
    if PacketType = ptPubrel then LFirst := LFirst or $02; // PUBREL has fixed flags=2

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, LFirst);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTSubscribePacket }

constructor TMQTTSubscribePacket.Create;
begin
  inherited Create(ptSubscribe);
  Version := mqttv311;
end;

procedure TMQTTSubscribePacket.WriteTo(AStream: TStream);
var
  LBody:    TBytesStream;
  LSub:     TMQTTSubscription;
  LSubOpts: Byte;
  LRL:      TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteWord(LBody, PacketID);
    if Version = mqttv50 then
      TMQTTCodec.WriteProperties(LBody, Properties);
    for LSub in Subscriptions do
    begin
      TMQTTCodec.WriteString(LBody, LSub.Topic);
      LSubOpts := Byte(LSub.QoS);
      if Version = mqttv50 then
      begin
        if LSub.NoLocal           then LSubOpts := LSubOpts or $04;
        if LSub.RetainAsPublished then LSubOpts := LSubOpts or $08;
        LSubOpts := LSubOpts or ((LSub.RetainHandling and $03) shl 4);
      end;
      TMQTTCodec.WriteByte(LBody, LSubOpts);
    end;

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, (Byte(ptSubscribe) shl 4) or $02); // SUBSCRIBE flags=2
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTSubackPacket }

constructor TMQTTSubackPacket.Create;
begin
  inherited Create(ptSuback);
  Version := mqttv311;
end;

procedure TMQTTSubackPacket.WriteTo(AStream: TStream);
var
  LBody: TBytesStream;
  LCode: TMQTTReasonCode;
  LRL:   TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteWord(LBody, PacketID);
    if Version = mqttv50 then
      TMQTTCodec.WriteProperties(LBody, Properties);
    for LCode in ReasonCodes do
      TMQTTCodec.WriteByte(LBody, LCode);

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, Byte(ptSuback) shl 4);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTUnsubscribePacket }

constructor TMQTTUnsubscribePacket.Create;
begin
  inherited Create(ptUnsubscribe);
  Version := mqttv311;
end;

procedure TMQTTUnsubscribePacket.WriteTo(AStream: TStream);
var
  LBody:  TBytesStream;
  LTopic: string;
  LRL:    TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteWord(LBody, PacketID);
    if Version = mqttv50 then
      TMQTTCodec.WriteProperties(LBody, Properties);
    for LTopic in Topics do
      TMQTTCodec.WriteString(LBody, LTopic);

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, (Byte(ptUnsubscribe) shl 4) or $02); // UNSUBSCRIBE flags=2
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTUnsubackPacket }

constructor TMQTTUnsubackPacket.Create;
begin
  inherited Create(ptUnsuback);
  Version := mqttv311;
end;

procedure TMQTTUnsubackPacket.WriteTo(AStream: TStream);
var
  LBody: TBytesStream;
  LCode: TMQTTReasonCode;
  LRL:   TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteWord(LBody, PacketID);
    if Version = mqttv50 then
    begin
      TMQTTCodec.WriteProperties(LBody, Properties);
      for LCode in ReasonCodes do
        TMQTTCodec.WriteByte(LBody, LCode);
    end;

    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, Byte(ptUnsuback) shl 4);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTPingPacket }

constructor TMQTTPingPacket.Create(AType: TMQTTPacketType);
begin
  inherited Create(AType);
end;

procedure TMQTTPingPacket.WriteTo(AStream: TStream);
begin
  TMQTTCodec.WriteByte(AStream, Byte(PacketType) shl 4);
  TMQTTCodec.WriteByte(AStream, 0); // remaining length = 0
end;

{ TMQTTDisconnectPacket }

constructor TMQTTDisconnectPacket.Create;
begin
  inherited Create(ptDisconnect);
  Version    := mqttv311;
  ReasonCode := MQTT_RC_NORMAL_DISCONNECT;
end;

procedure TMQTTDisconnectPacket.WriteTo(AStream: TStream);
var
  LBody: TBytesStream;
  LRL:   TBytes;
begin
  if Version = mqttv311 then
  begin
    TMQTTCodec.WriteByte(AStream, Byte(ptDisconnect) shl 4);
    TMQTTCodec.WriteByte(AStream, 0);
  end else
  begin
    LBody := TBytesStream.Create;
    try
      TMQTTCodec.WriteByte(LBody, ReasonCode);
      TMQTTCodec.WriteProperties(LBody, Properties);
      LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
      TMQTTCodec.WriteByte(AStream, Byte(ptDisconnect) shl 4);
      AStream.Write(LRL[0], Length(LRL));
      LBody.Position := 0;
      AStream.CopyFrom(LBody, LBody.Size);
    finally
      LBody.Free;
    end;
  end;
end;

{ TMQTTAuthPacket }

constructor TMQTTAuthPacket.Create;
begin
  inherited Create(ptAuth);
  ReasonCode := MQTT_RC_SUCCESS;
end;

procedure TMQTTAuthPacket.WriteTo(AStream: TStream);
var
  LBody: TBytesStream;
  LRL:   TBytes;
begin
  LBody := TBytesStream.Create;
  try
    TMQTTCodec.WriteByte(LBody, ReasonCode);
    TMQTTCodec.WriteProperties(LBody, Properties);
    LRL := TMQTTCodec.EncodeVarLen(LBody.Size);
    TMQTTCodec.WriteByte(AStream, Byte(ptAuth) shl 4);
    AStream.Write(LRL[0], Length(LRL));
    LBody.Position := 0;
    AStream.CopyFrom(LBody, LBody.Size);
  finally
    LBody.Free;
  end;
end;

{ TMQTTCodec }

class procedure TMQTTCodec.WriteByte(AStream: TStream; AValue: Byte);
begin
  AStream.Write(AValue, 1);
end;

class function TMQTTCodec.ReadByte(AStream: TStream): Byte;
begin
  if AStream.Read(Result, 1) <> 1 then
    raise EMQTTProtocolError.Create('Unexpected end of stream reading byte');
end;

class procedure TMQTTCodec.WriteWord(AStream: TStream; AValue: Word);
var
  B: array[0..1] of Byte;
begin
  B[0] := (AValue shr 8) and $FF;
  B[1] :=  AValue        and $FF;
  AStream.Write(B, 2);
end;

class function TMQTTCodec.ReadWord(AStream: TStream): Word;
var
  B: array[0..1] of Byte;
begin
  if AStream.Read(B, 2) <> 2 then
    raise EMQTTProtocolError.Create('Unexpected end of stream reading word');
  Result := (Word(B[0]) shl 8) or B[1];
end;

class procedure TMQTTCodec.WriteCardinal(AStream: TStream; AValue: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := (AValue shr 24) and $FF;
  B[1] := (AValue shr 16) and $FF;
  B[2] := (AValue shr  8) and $FF;
  B[3] :=  AValue         and $FF;
  AStream.Write(B, 4);
end;

class function TMQTTCodec.ReadCardinal(AStream: TStream): Cardinal;
var
  B: array[0..3] of Byte;
begin
  if AStream.Read(B, 4) <> 4 then
    raise EMQTTProtocolError.Create('Unexpected end of stream reading cardinal');
  Result := (Cardinal(B[0]) shl 24) or (Cardinal(B[1]) shl 16) or
            (Cardinal(B[2]) shl  8) or  Cardinal(B[3]);
end;

class procedure TMQTTCodec.WriteVarInt(AStream: TStream; AValue: Cardinal);
var
  LB: Byte;
begin
  repeat
    LB := AValue mod 128;
    AValue := AValue div 128;
    if AValue > 0 then LB := LB or $80;
    WriteByte(AStream, LB);
  until AValue = 0;
end;

class function TMQTTCodec.ReadVarInt(AStream: TStream; out AValue: Cardinal): Boolean;
var
  LB:  Byte;
  LMul: Cardinal;
begin
  AValue := 0;
  LMul   := 1;
  Result := False;
  repeat
    if AStream.Read(LB, 1) <> 1 then Exit;
    AValue := AValue + (LB and $7F) * LMul;
    LMul   := LMul * 128;
    if LMul > 128 * 128 * 128 then
      raise EMQTTProtocolError.Create('Variable integer overflow');
  until (LB and $80) = 0;
  Result := True;
end;

class procedure TMQTTCodec.WriteString(AStream: TStream; const AValue: string);
var
  LBytes: TBytes;
begin
  LBytes := TEncoding.UTF8.GetBytes(AValue);
  WriteWord(AStream, Length(LBytes));
  if Length(LBytes) > 0 then
    AStream.Write(LBytes[0], Length(LBytes));
end;

class function TMQTTCodec.ReadString(AStream: TStream): string;
var
  LBytes: TBytes;
  LLen:   Word;
begin
  LLen := ReadWord(AStream);
  if LLen = 0 then Exit('');
  SetLength(LBytes, LLen);
  if AStream.Read(LBytes[0], LLen) <> LLen then
    raise EMQTTProtocolError.Create('Unexpected end of stream reading string');
  Result := TEncoding.UTF8.GetString(LBytes);
end;

class procedure TMQTTCodec.WriteBytes(AStream: TStream; const AValue: TBytes);
begin
  WriteWord(AStream, Length(AValue));
  if Length(AValue) > 0 then
    AStream.Write(AValue[0], Length(AValue));
end;

class function TMQTTCodec.ReadBytes(AStream: TStream): TBytes;
var
  LLen: Word;
begin
  LLen := ReadWord(AStream);
  SetLength(Result, LLen);
  if (LLen > 0) and (AStream.Read(Result[0], LLen) <> LLen) then
    raise EMQTTProtocolError.Create('Unexpected end of stream reading bytes');
end;

class function TMQTTCodec.EncodeVarLen(ALength: Cardinal): TBytes;
var
  LB: Byte;
begin
  Result := nil;
  repeat
    LB := ALength mod 128;
    ALength := ALength div 128;
    if ALength > 0 then LB := LB or $80;
    Result := Result + [LB];
  until ALength = 0;
end;

class procedure TMQTTCodec.WriteProperties(AStream: TStream; const AProps: TMQTTProperties);
var
  LBuf:  TBytesStream;
  LPair: TMQTTUserProperty;
begin
  LBuf := TBytesStream.Create;
  try
    with AProps do
    begin
      if Has(propPayloadFormatIndicator)   then begin WriteByte(LBuf, $01); WriteByte(LBuf, PayloadFormatIndicator); end;
      if Has(propMessageExpiryInterval)    then begin WriteByte(LBuf, $02); WriteCardinal(LBuf, MessageExpiryInterval); end;
      if Has(propContentType)              then begin WriteByte(LBuf, $03); WriteString(LBuf, ContentType); end;
      if Has(propResponseTopic)            then begin WriteByte(LBuf, $08); WriteString(LBuf, ResponseTopic); end;
      if Has(propCorrelationData)          then begin WriteByte(LBuf, $09); WriteBytes(LBuf, CorrelationData); end;
      if Has(propSubscriptionIdentifier)   then begin WriteByte(LBuf, $0B); WriteVarInt(LBuf, SubscriptionIdentifier); end;
      if Has(propSessionExpiryInterval)    then begin WriteByte(LBuf, $11); WriteCardinal(LBuf, SessionExpiryInterval); end;
      if Has(propAssignedClientIdentifier) then begin WriteByte(LBuf, $12); WriteString(LBuf, AssignedClientIdentifier); end;
      if Has(propServerKeepAlive)          then begin WriteByte(LBuf, $13); WriteWord(LBuf, ServerKeepAlive); end;
      if Has(propAuthenticationMethod)     then begin WriteByte(LBuf, $15); WriteString(LBuf, AuthenticationMethod); end;
      if Has(propAuthenticationData)       then begin WriteByte(LBuf, $16); WriteBytes(LBuf, AuthenticationData); end;
      if Has(propRequestProblemInformation)then begin WriteByte(LBuf, $17); WriteByte(LBuf, RequestProblemInformation); end;
      if Has(propWillDelayInterval)        then begin WriteByte(LBuf, $18); WriteCardinal(LBuf, WillDelayInterval); end;
      if Has(propRequestResponseInformation) then begin WriteByte(LBuf, $19); WriteByte(LBuf, RequestResponseInformation); end;
      if Has(propResponseInformation)      then begin WriteByte(LBuf, $1A); WriteString(LBuf, ResponseInformation); end;
      if Has(propServerReference)          then begin WriteByte(LBuf, $1C); WriteString(LBuf, ServerReference); end;
      if Has(propReasonString)             then begin WriteByte(LBuf, $1F); WriteString(LBuf, ReasonString); end;
      if Has(propReceiveMaximum)           then begin WriteByte(LBuf, $21); WriteWord(LBuf, ReceiveMaximum); end;
      if Has(propTopicAliasMaximum)        then begin WriteByte(LBuf, $22); WriteWord(LBuf, TopicAliasMaximum); end;
      if Has(propTopicAlias)               then begin WriteByte(LBuf, $23); WriteWord(LBuf, TopicAlias); end;
      if Has(propMaximumQoS)               then begin WriteByte(LBuf, $24); WriteByte(LBuf, MaximumQoS); end;
      if Has(propRetainAvailable)          then begin WriteByte(LBuf, $25); WriteByte(LBuf, RetainAvailable); end;
      if Has(propMaximumPacketSize)        then begin WriteByte(LBuf, $27); WriteCardinal(LBuf, MaximumPacketSize); end;
      if Has(propWildcardSubAvailable)     then begin WriteByte(LBuf, $28); WriteByte(LBuf, WildcardSubAvailable); end;
      if Has(propSubIdentifierAvailable)   then begin WriteByte(LBuf, $29); WriteByte(LBuf, SubIdentifierAvailable); end;
      if Has(propSharedSubAvailable)       then begin WriteByte(LBuf, $2A); WriteByte(LBuf, SharedSubAvailable); end;
      for LPair in UserProperties do
      begin
        WriteByte(LBuf, $26);
        WriteString(LBuf, LPair.Key);
        WriteString(LBuf, LPair.Value);
      end;
    end;
    WriteVarInt(AStream, LBuf.Size);
    if LBuf.Size > 0 then
    begin
      LBuf.Position := 0;
      AStream.CopyFrom(LBuf, LBuf.Size);
    end;
  finally
    LBuf.Free;
  end;
end;

class procedure TMQTTCodec.ReadProperties(AStream: TStream; var AProps: TMQTTProperties);
var
  LPropLen: Cardinal;
  LStart:   Int64;
  LID:      Byte;
  LPair:    TMQTTUserProperty;
begin
  AProps.Clear;
  if not ReadVarInt(AStream, LPropLen) then
    raise EMQTTProtocolError.Create('Cannot read properties length');
  if LPropLen = 0 then Exit;

  LStart := AStream.Position;
  while (AStream.Position - LStart) < LPropLen do
  begin
    LID := ReadByte(AStream);
    case LID of
      $01: begin AProps.PayloadFormatIndicator   := ReadByte(AStream);     AProps.Mark(propPayloadFormatIndicator); end;
      $02: begin AProps.MessageExpiryInterval    := ReadCardinal(AStream); AProps.Mark(propMessageExpiryInterval); end;
      $03: begin AProps.ContentType              := ReadString(AStream);   AProps.Mark(propContentType); end;
      $08: begin AProps.ResponseTopic            := ReadString(AStream);   AProps.Mark(propResponseTopic); end;
      $09: begin AProps.CorrelationData          := ReadBytes(AStream);    AProps.Mark(propCorrelationData); end;
      $0B: begin ReadVarInt(AStream, AProps.SubscriptionIdentifier);       AProps.Mark(propSubscriptionIdentifier); end;
      $11: begin AProps.SessionExpiryInterval    := ReadCardinal(AStream); AProps.Mark(propSessionExpiryInterval); end;
      $12: begin AProps.AssignedClientIdentifier := ReadString(AStream);   AProps.Mark(propAssignedClientIdentifier); end;
      $13: begin AProps.ServerKeepAlive          := ReadWord(AStream);     AProps.Mark(propServerKeepAlive); end;
      $15: begin AProps.AuthenticationMethod     := ReadString(AStream);   AProps.Mark(propAuthenticationMethod); end;
      $16: begin AProps.AuthenticationData       := ReadBytes(AStream);    AProps.Mark(propAuthenticationData); end;
      $17: begin AProps.RequestProblemInformation:= ReadByte(AStream);     AProps.Mark(propRequestProblemInformation); end;
      $18: begin AProps.WillDelayInterval        := ReadCardinal(AStream); AProps.Mark(propWillDelayInterval); end;
      $19: begin AProps.RequestResponseInformation:=ReadByte(AStream);     AProps.Mark(propRequestResponseInformation); end;
      $1A: begin AProps.ResponseInformation      := ReadString(AStream);   AProps.Mark(propResponseInformation); end;
      $1C: begin AProps.ServerReference          := ReadString(AStream);   AProps.Mark(propServerReference); end;
      $1F: begin AProps.ReasonString             := ReadString(AStream);   AProps.Mark(propReasonString); end;
      $21: begin AProps.ReceiveMaximum           := ReadWord(AStream);     AProps.Mark(propReceiveMaximum); end;
      $22: begin AProps.TopicAliasMaximum        := ReadWord(AStream);     AProps.Mark(propTopicAliasMaximum); end;
      $23: begin AProps.TopicAlias               := ReadWord(AStream);     AProps.Mark(propTopicAlias); end;
      $24: begin AProps.MaximumQoS               := ReadByte(AStream);     AProps.Mark(propMaximumQoS); end;
      $25: begin AProps.RetainAvailable          := ReadByte(AStream);     AProps.Mark(propRetainAvailable); end;
      $27: begin AProps.MaximumPacketSize        := ReadCardinal(AStream); AProps.Mark(propMaximumPacketSize); end;
      $28: begin AProps.WildcardSubAvailable     := ReadByte(AStream);     AProps.Mark(propWildcardSubAvailable); end;
      $29: begin AProps.SubIdentifierAvailable   := ReadByte(AStream);     AProps.Mark(propSubIdentifierAvailable); end;
      $2A: begin AProps.SharedSubAvailable       := ReadByte(AStream);     AProps.Mark(propSharedSubAvailable); end;
      $26: begin
             LPair.Key   := ReadString(AStream);
             LPair.Value := ReadString(AStream);
             AProps.UserProperties := AProps.UserProperties + [LPair];
             AProps.Mark(propUserProperty);
           end;
    else
      raise EMQTTProtocolError.CreateFmt('Unknown property ID: $%x', [LID]);
    end;
  end;
end;

class function TMQTTCodec.ReadPacket(AStream: TStream; AVersion: TMQTTVersion): TMQTTPacket;
var
  LFirst:     Byte;
  LPktType:   TMQTTPacketType;
  LFlags:     Byte;
  LRemaining: Cardinal;
begin
  Result := nil;
  if AStream.Read(LFirst, 1) <> 1 then Exit;

  LPktType := TMQTTPacketType(LFirst shr 4);
  LFlags   := LFirst and $0F;

  if not ReadVarInt(AStream, LRemaining) then
    raise EMQTTProtocolError.Create('Cannot read remaining length');

  case LPktType of
    ptConnect:
      begin
        var LPkt := TMQTTConnectPacket.Create;
        ReadConnectBody(AStream, LPkt);
        Result := LPkt;
      end;
    ptConnack:
      begin
        var LPkt := TMQTTConnackPacket.Create;
        LPkt.Version := AVersion;
        ReadConnackBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptPublish:
      begin
        var LPkt := TMQTTPublishPacket.Create;
        LPkt.Version := AVersion;
        ReadPublishBody(AStream, LPkt, LFlags, LRemaining);
        Result := LPkt;
      end;
    ptPuback, ptPubrec, ptPubrel, ptPubcomp:
      begin
        var LPkt := TMQTTAckPacket.Create(LPktType, 0);
        LPkt.Version := AVersion;
        ReadAckBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptSubscribe:
      begin
        var LPkt := TMQTTSubscribePacket.Create;
        LPkt.Version := AVersion;
        ReadSubscribeBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptSuback:
      begin
        var LPkt := TMQTTSubackPacket.Create;
        LPkt.Version := AVersion;
        ReadSubackBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptUnsubscribe:
      begin
        var LPkt := TMQTTUnsubscribePacket.Create;
        LPkt.Version := AVersion;
        ReadUnsubscribeBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptUnsuback:
      begin
        var LPkt := TMQTTUnsubackPacket.Create;
        LPkt.Version := AVersion;
        ReadUnsubackBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptPingreq:  Result := TMQTTPingPacket.Create(ptPingreq);
    ptPingresp: Result := TMQTTPingPacket.Create(ptPingresp);
    ptDisconnect:
      begin
        var LPkt := TMQTTDisconnectPacket.Create;
        LPkt.Version := AVersion;
        ReadDisconnectBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
    ptAuth:
      begin
        var LPkt := TMQTTAuthPacket.Create;
        ReadAuthBody(AStream, LPkt, LRemaining);
        Result := LPkt;
      end;
  else
    raise EMQTTProtocolError.CreateFmt('Unknown packet type: %d', [Byte(LPktType)]);
  end;
end;

class procedure TMQTTCodec.WritePacket(AStream: TStream; APacket: TMQTTPacket);
begin
  APacket.WriteTo(AStream);
end;

class procedure TMQTTCodec.ReadConnectBody(AStream: TStream; APacket: TMQTTConnectPacket);
var
  LProto:  string;
  LLevel:  Byte;
  LFlags:  Byte;
begin
  LProto := ReadString(AStream);
  if (LProto <> 'MQTT') and (LProto <> 'MQIsdp') then
    raise EMQTTProtocolError.Create('Unknown protocol name: ' + LProto);
  LLevel := ReadByte(AStream);

  if LLevel = 4 then APacket.Options.Version := mqttv311
  else if LLevel = 5 then APacket.Options.Version := mqttv50
  else raise EMQTTProtocolError.CreateFmt('Unsupported protocol level: %d', [LLevel]);

  LFlags := ReadByte(AStream);
  APacket.Options.CleanStart  := (LFlags and $02) <> 0;
  APacket.Options.HasWill     := (LFlags and $04) <> 0;
  APacket.Options.Will.QoS    := TMQTTQoS((LFlags and $18) shr 3);
  APacket.Options.Will.Retain := (LFlags and $20) <> 0;
  APacket.Options.HasPassword := (LFlags and $40) <> 0;
  APacket.Options.HasUsername := (LFlags and $80) <> 0;
  APacket.Options.KeepAlive   := ReadWord(AStream);

  if APacket.Options.Version = mqttv50 then
    ReadProperties(AStream, APacket.Options.Properties);

  APacket.Options.ClientID := ReadString(AStream);

  if APacket.Options.HasWill then
  begin
    if APacket.Options.Version = mqttv50 then
      ReadProperties(AStream, APacket.Options.Will.Properties);
    APacket.Options.Will.Topic   := ReadString(AStream);
    APacket.Options.Will.Payload := ReadBytes(AStream);
  end;

  if APacket.Options.HasUsername then APacket.Options.Username := ReadString(AStream);
  if APacket.Options.HasPassword then APacket.Options.Password := ReadBytes(AStream);
end;

class procedure TMQTTCodec.ReadConnackBody(AStream: TStream; APacket: TMQTTConnackPacket; ARemaining: Cardinal);
begin
  APacket.SessionPresent := (ReadByte(AStream) and $01) <> 0;
  APacket.ReasonCode     := ReadByte(AStream);
  if (APacket.Version = mqttv50) and (ARemaining > 2) then
    ReadProperties(AStream, APacket.Properties);
end;

class procedure TMQTTCodec.ReadPublishBody(AStream: TStream; APacket: TMQTTPublishPacket; AFlags: Byte; ARemaining: Cardinal);
var
  LStart:      Int64;
  LPayloadLen: Int64;
begin
  LStart := AStream.Position;

  APacket.Duplicate := (AFlags and $08) <> 0;
  APacket.QoS       := TMQTTQoS((AFlags and $06) shr 1);
  APacket.Retain    := (AFlags and $01) <> 0;
  APacket.Topic     := ReadString(AStream);

  if APacket.QoS in [qos1, qos2] then
    APacket.PacketID := ReadWord(AStream);

  if APacket.Version = mqttv50 then
    ReadProperties(AStream, APacket.Properties);

  LPayloadLen := Int64(ARemaining) - (AStream.Position - LStart);
  if LPayloadLen > 0 then
  begin
    SetLength(APacket.Payload, LPayloadLen);
    AStream.Read(APacket.Payload[0], LPayloadLen);
  end;
end;

class procedure TMQTTCodec.ReadAckBody(AStream: TStream; APacket: TMQTTAckPacket; ARemaining: Cardinal);
begin
  APacket.PacketID := ReadWord(AStream);
  if (APacket.Version = mqttv50) and (ARemaining > 2) then
  begin
    APacket.ReasonCode := ReadByte(AStream);
    if ARemaining > 3 then
      ReadProperties(AStream, APacket.Properties);
  end;
end;

class procedure TMQTTCodec.ReadSubscribeBody(AStream: TStream; APacket: TMQTTSubscribePacket; ARemaining: Cardinal);
var
  LStart:  Int64;
  LSub:    TMQTTSubscription;
  LSubOpt: Byte;
begin
  LStart := AStream.Position;
  APacket.PacketID := ReadWord(AStream);

  if APacket.Version = mqttv50 then
    ReadProperties(AStream, APacket.Properties);

  while (AStream.Position - LStart) < ARemaining do
  begin
    LSub := Default(TMQTTSubscription);
    LSub.Topic := ReadString(AStream);
    LSubOpt    := ReadByte(AStream);
    LSub.QoS   := TMQTTQoS(LSubOpt and $03);
    if APacket.Version = mqttv50 then
    begin
      LSub.NoLocal           := (LSubOpt and $04) <> 0;
      LSub.RetainAsPublished := (LSubOpt and $08) <> 0;
      LSub.RetainHandling    := (LSubOpt shr 4) and $03;
    end;
    APacket.Subscriptions := APacket.Subscriptions + [LSub];
  end;
end;

class procedure TMQTTCodec.ReadSubackBody(AStream: TStream; APacket: TMQTTSubackPacket; ARemaining: Cardinal);
var
  LStart: Int64;
begin
  LStart := AStream.Position;
  APacket.PacketID := ReadWord(AStream);
  if APacket.Version = mqttv50 then
    ReadProperties(AStream, APacket.Properties);
  while (AStream.Position - LStart) < ARemaining do
    APacket.ReasonCodes := APacket.ReasonCodes + [ReadByte(AStream)];
end;

class procedure TMQTTCodec.ReadUnsubscribeBody(AStream: TStream; APacket: TMQTTUnsubscribePacket; ARemaining: Cardinal);
var
  LStart: Int64;
begin
  LStart := AStream.Position;
  APacket.PacketID := ReadWord(AStream);
  if APacket.Version = mqttv50 then
    ReadProperties(AStream, APacket.Properties);
  while (AStream.Position - LStart) < ARemaining do
    APacket.Topics := APacket.Topics + [ReadString(AStream)];
end;

class procedure TMQTTCodec.ReadUnsubackBody(AStream: TStream; APacket: TMQTTUnsubackPacket; ARemaining: Cardinal);
var
  LStart: Int64;
begin
  LStart := AStream.Position;
  APacket.PacketID := ReadWord(AStream);
  if APacket.Version = mqttv50 then
  begin
    ReadProperties(AStream, APacket.Properties);
    while (AStream.Position - LStart) < ARemaining do
      APacket.ReasonCodes := APacket.ReasonCodes + [ReadByte(AStream)];
  end;
end;

class procedure TMQTTCodec.ReadDisconnectBody(AStream: TStream; APacket: TMQTTDisconnectPacket; ARemaining: Cardinal);
begin
  if (APacket.Version = mqttv50) and (ARemaining >= 1) then
  begin
    APacket.ReasonCode := ReadByte(AStream);
    if ARemaining > 1 then
      ReadProperties(AStream, APacket.Properties);
  end;
end;

class procedure TMQTTCodec.ReadAuthBody(AStream: TStream; APacket: TMQTTAuthPacket; ARemaining: Cardinal);
begin
  if ARemaining >= 1 then
  begin
    APacket.ReasonCode := ReadByte(AStream);
    if ARemaining > 1 then
      ReadProperties(AStream, APacket.Properties);
  end;
end;

end.
