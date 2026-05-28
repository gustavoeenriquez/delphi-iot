unit CoAP.Server;

{
  CoAP UDP server (RFC 7252).

  Register resource handlers by URI path. Incoming CON requests get a
  piggybacked ACK; NON requests get a NON response.  Unrecognised paths
  receive a 4.04 Not Found.  Malformed messages are silently dropped.

  Usage:
    Server := TCoAPServer.Create;
    Server.AddResource('/hello',
      procedure(const AReq: TCoAPMessage; var AResp: TCoAPMessage)
      begin
        AResp.SetPayloadStr('Hello World');
        AResp.Code := COAP_CONTENT;
      end);
    Server.Start(5683);
    ...
    Server.Stop;
    Server.Free;
}

interface

uses
  System.SysUtils,
  System.SyncObjs,
  System.Generics.Collections,
  IdUDPServer,
  IdUDPBase,
  IdSocketHandle,
  IdGlobal,
  CoAP.Types,
  CoAP.Codec;

type
  // Handler receives the request, fills AResp.Code + AResp.Payload.
  // AResp is pre-initialised as a piggybacked ACK; handler only needs
  // to set Code and, optionally, Payload / options.
  TCoAPResourceHandler = reference to procedure(
    const ARequest: TCoAPMessage;
    var   AResponse: TCoAPMessage);

  TCoAPServer = class
  private
    FSocket:    TIdUDPServer;
    FHandlers:  TDictionary<string, TCoAPResourceHandler>;
    FLock:      TCriticalSection;

    procedure OnUDPRead(AThread: TIdUDPListenerThread;
                        const AData: TIdBytes;
                        ABinding: TIdSocketHandle);
    procedure SendBytes(ABinding: TIdSocketHandle; const AData: TBytes);
  public
    constructor Create;
    destructor  Destroy; override;

    procedure Start(APort: Integer = COAP_DEFAULT_PORT);
    procedure Stop;
    function  IsActive: Boolean;

    // APath must match UriPath exactly (e.g. 'sensors/temp', without leading slash)
    procedure AddResource(const APath: string; AHandler: TCoAPResourceHandler);
    procedure RemoveResource(const APath: string);
  end;

implementation

{ TCoAPServer }

constructor TCoAPServer.Create;
begin
  inherited;
  FSocket   := TIdUDPServer.Create(nil);
  FHandlers := TDictionary<string, TCoAPResourceHandler>.Create;
  FLock     := TCriticalSection.Create;
  FSocket.OnUDPRead  := OnUDPRead;
  FSocket.ThreadedEvent := True;
end;

destructor TCoAPServer.Destroy;
begin
  Stop;
  FSocket.Free;
  FHandlers.Free;
  FLock.Free;
  inherited;
end;

procedure TCoAPServer.Start(APort: Integer);
begin
  FSocket.DefaultPort := APort;
  FSocket.Active := True;
end;

procedure TCoAPServer.Stop;
begin
  if FSocket.Active then
    FSocket.Active := False;
end;

function TCoAPServer.IsActive: Boolean;
begin
  Result := FSocket.Active;
end;

procedure TCoAPServer.AddResource(const APath: string;
                                    AHandler: TCoAPResourceHandler);
var
  LPath: string;
begin
  LPath := APath.TrimLeft(['/']);
  FLock.Enter;
  try
    FHandlers.AddOrSetValue(LPath, AHandler);
  finally
    FLock.Leave;
  end;
end;

procedure TCoAPServer.RemoveResource(const APath: string);
begin
  FLock.Enter;
  try
    FHandlers.Remove(APath.TrimLeft(['/']));
  finally
    FLock.Leave;
  end;
end;

procedure TCoAPServer.SendBytes(ABinding: TIdSocketHandle; const AData: TBytes);
var
  LBuf: TIdBytes;
begin
  SetLength(LBuf, Length(AData));
  if Length(AData) > 0 then
    Move(AData[0], LBuf[0], Length(AData));
  ABinding.SendTo(ABinding.PeerIP, ABinding.PeerPort, LBuf, ABinding.IPVersion);
end;

procedure TCoAPServer.OnUDPRead(AThread: TIdUDPListenerThread;
                                 const AData: TIdBytes;
                                 ABinding: TIdSocketHandle);
var
  LBytes:    TBytes;
  LReq:      TCoAPMessage;
  LResp:     TCoAPMessage;
  LHandler:  TCoAPResourceHandler;
  LPath:     string;
  LFound:    Boolean;
begin
  // Convert TIdBytes → TBytes
  SetLength(LBytes, Length(AData));
  if Length(AData) > 0 then
    Move(AData[0], LBytes[0], Length(AData));

  // Silently drop malformed frames
  try
    LReq := TCoAPCodec.Decode(LBytes);
  except
    Exit;
  end;

  // Only handle requests; ignore ACK/RST not destined for a pending CON
  if not LReq.IsRequest then
    Exit;

  // RST to any ping-style Empty CON
  if LReq.Code = COAP_EMPTY then
  begin
    if LReq.MessageType = cmtCON then
      SendBytes(ABinding, TCoAPCodec.Encode(TCoAPCodec.MakeReset(LReq)));
    Exit;
  end;

  // Build a default piggyback ACK (CON request) or NON response (NON request)
  if LReq.MessageType = cmtCON then
    LResp := TCoAPCodec.MakePiggybackAck(LReq, COAP_CONTENT)
  else
  begin
    // NON response: new message ID, same token, NON type
    LResp.Version     := 1;
    LResp.MessageType := cmtNON;
    LResp.Code        := COAP_CONTENT;
    LResp.MessageID   := LReq.MessageID;
    LResp.Token       := LReq.Token;
    SetLength(LResp.Options, 0);
    SetLength(LResp.Payload, 0);
  end;

  // Look up handler
  LPath := LReq.UriPath;
  FLock.Enter;
  try
    LFound := FHandlers.TryGetValue(LPath, LHandler);
  finally
    FLock.Leave;
  end;

  if not LFound then
  begin
    LResp.Code := COAP_NOT_FOUND;
    SetLength(LResp.Payload, 0);
    SendBytes(ABinding, TCoAPCodec.Encode(LResp));
    Exit;
  end;

  try
    LHandler(LReq, LResp);
  except
    on E: Exception do
    begin
      LResp.Code := COAP_INTERNAL_ERROR;
      LResp.SetPayloadStr(E.Message);
    end;
  end;

  SendBytes(ABinding, TCoAPCodec.Encode(LResp));
end;

end.
