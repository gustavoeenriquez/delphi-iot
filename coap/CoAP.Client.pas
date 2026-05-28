unit CoAP.Client;

{
  CoAP UDP client (RFC 7252).

  CON messages are retransmitted up to MaxRetransmit times (default 4)
  with exponential back-off.  The initial timeout is AckTimeout ± 25%
  (RFC 7252 §4.8 ACK_RANDOM_FACTOR = 1.5; we use 1.0–1.25 for simplicity).

  NON requests are sent once (fire-and-forget); no response is awaited.

  Usage:
    Client := TCoAPClient.Create;
    Client.Host := '192.168.1.100';
    Response := Client.Get('/sensors/temp');
    Client.Free;
}

interface

uses
  System.SysUtils,
  System.Diagnostics,
  System.SyncObjs,
  IdUDPClient,
  IdGlobal,
  CoAP.Types,
  CoAP.Codec;

type
  TCoAPClient = class
  private
    FSocket:         TIdUDPClient;
    FLock:           TCriticalSection;
    FHost:           string;
    FPort:           Integer;
    FMsgIDCounter:   Word;
    FAckTimeout:     Integer;   // ms
    FMaxRetransmit:  Integer;

    function  NextMsgID: Word;
    function  NextToken(ALen: Integer = 4): TBytes;
    procedure RawSend(const AData: TBytes);
    function  TryReceive(AMsgID: Word; const AToken: TBytes;
                          ATimeoutMs: Integer): TCoAPMessage;
    function  SendCON(const AMsg: TCoAPMessage): TCoAPMessage;
    procedure SendNON(const AMsg: TCoAPMessage);
    function  BuildRequest(AType: TCoAPMessageType; ACode: Byte;
                            const APath: string;
                            const APayload: TBytes = nil;
                            AContentFormat: Integer = -1): TCoAPMessage;
  public
    constructor Create;
    destructor  Destroy; override;

    function Get   (const APath: string; AConfirmable: Boolean = True): TCoAPMessage;
    function Post  (const APath: string; const APayload: TBytes;
                    AContentFormat: Integer = -1;
                    AConfirmable: Boolean = True): TCoAPMessage;
    function Put   (const APath: string; const APayload: TBytes;
                    AContentFormat: Integer = -1;
                    AConfirmable: Boolean = True): TCoAPMessage;
    function Delete(const APath: string; AConfirmable: Boolean = True): TCoAPMessage;

    property Host:          string  read FHost          write FHost;
    property Port:          Integer read FPort          write FPort;
    property AckTimeout:    Integer read FAckTimeout    write FAckTimeout;    // default 2000 ms
    property MaxRetransmit: Integer read FMaxRetransmit write FMaxRetransmit; // default 4
  end;

implementation

uses
  IdStack;

{ TCoAPClient }

constructor TCoAPClient.Create;
begin
  inherited;
  FSocket        := TIdUDPClient.Create(nil);
  FLock          := TCriticalSection.Create;
  FHost          := '127.0.0.1';
  FPort          := COAP_DEFAULT_PORT;
  FMsgIDCounter  := Random(High(Word));
  FAckTimeout    := 2000;
  FMaxRetransmit := 4;
end;

destructor TCoAPClient.Destroy;
begin
  if FSocket.Active then
    FSocket.Active := False;
  FSocket.Free;
  FLock.Free;
  inherited;
end;

function TCoAPClient.NextMsgID: Word;
begin
  FLock.Enter;
  try
    Inc(FMsgIDCounter);
    Result := FMsgIDCounter;
  finally
    FLock.Leave;
  end;
end;

function TCoAPClient.NextToken(ALen: Integer): TBytes;
var
  I: Integer;
begin
  SetLength(Result, ALen);
  for I := 0 to ALen - 1 do
    Result[I] := Random(256);
end;

procedure TCoAPClient.RawSend(const AData: TBytes);
var
  LBuf: TIdBytes;
begin
  SetLength(LBuf, Length(AData));
  if Length(AData) > 0 then
    Move(AData[0], LBuf[0], Length(AData));
  FSocket.SendBuffer(FHost, FPort, LBuf);
end;

function TCoAPClient.TryReceive(AMsgID: Word; const AToken: TBytes;
                                  ATimeoutMs: Integer): TCoAPMessage;
var
  LBuf:     TIdBytes;
  LBytes:   TBytes;
  LMsg:     TCoAPMessage;
  LWatch:   TStopwatch;
  LRemain:  Integer;
  LActual:  Integer;
begin
  LWatch := TStopwatch.StartNew;
  repeat
    LRemain := ATimeoutMs - Integer(LWatch.ElapsedMilliseconds);
    if LRemain <= 0 then
      raise ECoAPTimeout.Create('CoAP receive timeout');

    // Pre-allocate: RecvFrom uses buffer length as the max receive size.
    // ReceiveBuffer returns 0 on timeout (Readable returned False) — no exception.
    SetLength(LBuf, 1500);
    LActual := FSocket.ReceiveBuffer(LBuf, LRemain);

    if LActual = 0 then
      raise ECoAPTimeout.Create('CoAP receive timeout');

    SetLength(LBytes, LActual);
    Move(LBuf[0], LBytes[0], LActual);

    LMsg := TCoAPCodec.Decode(LBytes);

    // Accept if message-ID matches (piggybacked ACK) or token matches
    // (separate response to a NON/CON)
    if LMsg.MessageID = AMsgID then
    begin
      if (LMsg.MessageType = cmtRST) then
        raise ECoAPReset.Create('CoAP RST received');
      Result := LMsg;
      Exit;
    end;

    if (Length(LMsg.Token) > 0) and (Length(AToken) = Length(LMsg.Token)) and
       CompareMem(@AToken[0], @LMsg.Token[0], Length(AToken)) then
    begin
      Result := LMsg;
      Exit;
    end;

    // Stale / unrelated packet — keep waiting
  until False;
end;

function TCoAPClient.SendCON(const AMsg: TCoAPMessage): TCoAPMessage;
var
  LData:    TBytes;
  LTimeout: Integer;
  I:        Integer;
begin
  LData    := TCoAPCodec.Encode(AMsg);
  // Initial timeout in [AckTimeout .. AckTimeout * 1.25]
  LTimeout := FAckTimeout + Random(FAckTimeout div 4);

  FLock.Enter;
  try
    FSocket.Host := FHost;
    FSocket.Port := FPort;
    if not FSocket.Active then
      FSocket.Active := True;

    for I := 0 to FMaxRetransmit do
    begin
      RawSend(LData);
      try
        Result := TryReceive(AMsg.MessageID, AMsg.Token, LTimeout);
        Exit;
      except
        on ECoAPTimeout do
        begin
          if I = FMaxRetransmit then
            raise ECoAPTimeout.CreateFmt(
              'CoAP: no ACK after %d retransmits', [FMaxRetransmit]);
          LTimeout := LTimeout * 2;   // exponential back-off
        end;
      end;
    end;
  finally
    FSocket.Active := False;
    FLock.Leave;
  end;
end;

procedure TCoAPClient.SendNON(const AMsg: TCoAPMessage);
var
  LData: TBytes;
begin
  LData := TCoAPCodec.Encode(AMsg);
  FLock.Enter;
  try
    FSocket.Host := FHost;
    FSocket.Port := FPort;
    if not FSocket.Active then
      FSocket.Active := True;
    RawSend(LData);
  finally
    FSocket.Active := False;
    FLock.Leave;
  end;
end;

function TCoAPClient.BuildRequest(AType: TCoAPMessageType; ACode: Byte;
                                   const APath: string;
                                   const APayload: TBytes;
                                   AContentFormat: Integer): TCoAPMessage;
begin
  Result := TCoAPCodec.MakeRequest(
    AType, ACode, NextMsgID, NextToken, APath, APayload, AContentFormat);
end;

function TCoAPClient.Get(const APath: string; AConfirmable: Boolean): TCoAPMessage;
var
  LMsg: TCoAPMessage;
begin
  if AConfirmable then
  begin
    LMsg := BuildRequest(cmtCON, COAP_GET, APath);
    Result := SendCON(LMsg);
  end
  else
  begin
    LMsg := BuildRequest(cmtNON, COAP_GET, APath);
    SendNON(LMsg);
    Result := Default(TCoAPMessage);
  end;
end;

function TCoAPClient.Post(const APath: string; const APayload: TBytes;
                           AContentFormat: Integer; AConfirmable: Boolean): TCoAPMessage;
var
  LMsg: TCoAPMessage;
begin
  if AConfirmable then
  begin
    LMsg := BuildRequest(cmtCON, COAP_POST, APath, APayload, AContentFormat);
    Result := SendCON(LMsg);
  end
  else
  begin
    LMsg := BuildRequest(cmtNON, COAP_POST, APath, APayload, AContentFormat);
    SendNON(LMsg);
    Result := Default(TCoAPMessage);
  end;
end;

function TCoAPClient.Put(const APath: string; const APayload: TBytes;
                          AContentFormat: Integer; AConfirmable: Boolean): TCoAPMessage;
var
  LMsg: TCoAPMessage;
begin
  if AConfirmable then
  begin
    LMsg := BuildRequest(cmtCON, COAP_PUT, APath, APayload, AContentFormat);
    Result := SendCON(LMsg);
  end
  else
  begin
    LMsg := BuildRequest(cmtNON, COAP_PUT, APath, APayload, AContentFormat);
    SendNON(LMsg);
    Result := Default(TCoAPMessage);
  end;
end;

function TCoAPClient.Delete(const APath: string; AConfirmable: Boolean): TCoAPMessage;
var
  LMsg: TCoAPMessage;
begin
  if AConfirmable then
  begin
    LMsg := BuildRequest(cmtCON, COAP_DELETE, APath);
    Result := SendCON(LMsg);
  end
  else
  begin
    LMsg := BuildRequest(cmtNON, COAP_DELETE, APath);
    SendNON(LMsg);
    Result := Default(TCoAPMessage);
  end;
end;

end.
