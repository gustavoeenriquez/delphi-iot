unit CoAP.Types;

{
  CoAP (Constrained Application Protocol) — RFC 7252 types.

  Code byte format: class(3 bits).detail(5 bits) packed as (class shl 5) or detail
    0.00 = Empty
    0.01 = GET   0.02 = POST   0.03 = PUT   0.04 = DELETE
    2.01 = Created … 2.05 = Content
    4.00 = Bad Request … 4.15 = Unsupported Content-Format
    5.00 = Internal Server Error … 5.05 = Proxying Not Supported
}

interface

uses
  System.SysUtils;

type
  // ── Message types ──────────────────────────────────────────────────────────
  TCoAPMessageType = (
    cmtCON = 0,   // Confirmable — must be ACKed or RSTed
    cmtNON = 1,   // Non-confirmable
    cmtACK = 2,   // Acknowledgement
    cmtRST = 3    // Reset
  );

  // ── Option numbers ─────────────────────────────────────────────────────────
  TCoAPOptionNumber = (
    conIfMatch        = 1,
    conUriHost        = 3,
    conETag           = 4,
    conIfNoneMatch    = 5,
    conObserve        = 6,
    conUriPort        = 7,
    conLocationPath   = 8,
    conUriPath        = 11,
    conContentFormat  = 12,
    conMaxAge         = 14,
    conUriQuery       = 15,
    conAccept         = 17,
    conLocationQuery  = 20,
    conBlock2         = 23,
    conBlock1         = 27,
    conSize2          = 28,
    conProxyUri       = 35,
    conProxyScheme    = 39,
    conSize1          = 60
  );

  // ── Content formats ────────────────────────────────────────────────────────
  TCoAPContentFormat = (
    ccfTextPlain      = 0,
    ccfAppLinkFormat  = 40,
    ccfAppXML         = 41,
    ccfAppOctetStream = 42,
    ccfAppEXI         = 47,
    ccfAppJSON        = 50,
    ccfAppCBOR        = 60
  );

const
  // ── Request codes ──────────────────────────────────────────────────────────
  COAP_EMPTY  = $00;
  COAP_GET    = $01;
  COAP_POST   = $02;
  COAP_PUT    = $03;
  COAP_DELETE = $04;

  // ── 2.xx Success ───────────────────────────────────────────────────────────
  COAP_CREATED  = $41;  // 2.01
  COAP_DELETED  = $42;  // 2.02
  COAP_VALID    = $43;  // 2.03
  COAP_CHANGED  = $44;  // 2.04
  COAP_CONTENT  = $45;  // 2.05

  // ── 4.xx Client Error ──────────────────────────────────────────────────────
  COAP_BAD_REQUEST         = $80;  // 4.00
  COAP_UNAUTHORIZED        = $81;  // 4.01
  COAP_BAD_OPTION          = $82;  // 4.02
  COAP_FORBIDDEN           = $83;  // 4.03
  COAP_NOT_FOUND           = $84;  // 4.04
  COAP_METHOD_NOT_ALLOWED  = $85;  // 4.05
  COAP_NOT_ACCEPTABLE      = $86;  // 4.06
  COAP_REQUEST_TOO_LARGE   = $8D;  // 4.13
  COAP_UNSUPPORTED_FORMAT  = $8F;  // 4.15

  // ── 5.xx Server Error ──────────────────────────────────────────────────────
  COAP_INTERNAL_ERROR          = $A0;  // 5.00
  COAP_NOT_IMPLEMENTED         = $A1;  // 5.01
  COAP_BAD_GATEWAY             = $A2;  // 5.02
  COAP_SERVICE_UNAVAILABLE     = $A3;  // 5.03
  COAP_GATEWAY_TIMEOUT         = $A4;  // 5.04
  COAP_PROXYING_NOT_SUPPORTED  = $A5;  // 5.05

  // ── Default CoAP port ──────────────────────────────────────────────────────
  COAP_DEFAULT_PORT      = 5683;
  COAP_DEFAULT_PORT_DTLS = 5684;

type
  TCoAPOption = record
    Number: Word;
    Value:  TBytes;
  end;

  TCoAPMessage = record
    Version:     Byte;               // always 1
    MessageType: TCoAPMessageType;
    Code:        Byte;
    MessageID:   Word;
    Token:       TBytes;             // 0..8 bytes
    Options:     TArray<TCoAPOption>;
    Payload:     TBytes;

    function  CodeString: string;
    function  IsRequest: Boolean;
    function  IsSuccess: Boolean;
    function  IsClientError: Boolean;
    function  IsServerError: Boolean;
    function  UriPath: string;
    function  UriQuery: string;
    function  ContentFormat: Integer; // -1 if absent
    procedure AddOption(ANumber: Word; const AValue: TBytes);
    procedure AddOptionStr(ANumber: Word; const AValue: string);
    procedure AddOptionUInt(ANumber: Word; AValue: Cardinal);
    procedure SetUriPath(const APath: string);
    procedure SetPayloadStr(const AText: string);
    function  PayloadStr: string;
  end;

  // ── Exceptions ─────────────────────────────────────────────────────────────
  ECoAPError       = class(Exception);
  ECoAPTimeout     = class(ECoAPError);
  ECoAPReset       = class(ECoAPError);
  ECoAPDecodeError = class(ECoAPError);

function CoAPCodeString(ACode: Byte): string;

implementation

function CoAPCodeString(ACode: Byte): string;
begin
  Result := Format('%d.%2.2d', [(ACode shr 5) and $07, ACode and $1F]);
end;

{ TCoAPMessage }

function TCoAPMessage.CodeString: string;
begin
  Result := CoAPCodeString(Code);
end;

function TCoAPMessage.IsRequest: Boolean;
begin
  Result := (Code shr 5) = 0;
end;

function TCoAPMessage.IsSuccess: Boolean;
begin
  Result := (Code shr 5) = 2;
end;

function TCoAPMessage.IsClientError: Boolean;
begin
  Result := (Code shr 5) = 4;
end;

function TCoAPMessage.IsServerError: Boolean;
begin
  Result := (Code shr 5) = 5;
end;

function TCoAPMessage.UriPath: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Options) do
    if Options[I].Number = Word(conUriPath) then
    begin
      if Result <> '' then Result := Result + '/';
      Result := Result + TEncoding.UTF8.GetString(Options[I].Value);
    end;
end;

function TCoAPMessage.UriQuery: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Options) do
    if Options[I].Number = Word(conUriQuery) then
    begin
      if Result <> '' then Result := Result + '&';
      Result := Result + TEncoding.UTF8.GetString(Options[I].Value);
    end;
end;

function TCoAPMessage.ContentFormat: Integer;
var
  I: Integer;
begin
  for I := 0 to High(Options) do
    if Options[I].Number = Word(conContentFormat) then
    begin
      case Length(Options[I].Value) of
        0: Result := 0;
        1: Result := Options[I].Value[0];
        2: Result := (Options[I].Value[0] shl 8) or Options[I].Value[1];
      else Result := -1;
      end;
      Exit;
    end;
  Result := -1;
end;

procedure TCoAPMessage.AddOption(ANumber: Word; const AValue: TBytes);
var
  LIdx: Integer;
begin
  LIdx := Length(Options);
  SetLength(Options, LIdx + 1);
  Options[LIdx].Number := ANumber;
  Options[LIdx].Value  := AValue;
end;

procedure TCoAPMessage.AddOptionStr(ANumber: Word; const AValue: string);
begin
  AddOption(ANumber, TEncoding.UTF8.GetBytes(AValue));
end;

procedure TCoAPMessage.AddOptionUInt(ANumber: Word; AValue: Cardinal);
var
  LBytes: TBytes;
begin
  if AValue = 0 then
    SetLength(LBytes, 0)
  else if AValue <= $FF then
  begin
    SetLength(LBytes, 1);
    LBytes[0] := AValue;
  end
  else if AValue <= $FFFF then
  begin
    SetLength(LBytes, 2);
    LBytes[0] := (AValue shr 8) and $FF;
    LBytes[1] := AValue and $FF;
  end
  else
  begin
    SetLength(LBytes, 4);
    LBytes[0] := (AValue shr 24) and $FF;
    LBytes[1] := (AValue shr 16) and $FF;
    LBytes[2] := (AValue shr  8) and $FF;
    LBytes[3] := AValue and $FF;
  end;
  AddOption(ANumber, LBytes);
end;

procedure TCoAPMessage.SetUriPath(const APath: string);
var
  LParts: TArray<string>;
  LPart:  string;
  I:      Integer;
begin
  // Remove existing Uri-Path options
  for I := High(Options) downto 0 do
    if Options[I].Number = Word(conUriPath) then
    begin
      Delete(Options, I, 1);
    end;

  if APath = '' then Exit;
  LParts := APath.TrimLeft(['/', '.']).Split(['/']);
  for LPart in LParts do
    if LPart <> '' then
      AddOptionStr(Word(conUriPath), LPart);
end;

procedure TCoAPMessage.SetPayloadStr(const AText: string);
begin
  Payload := TEncoding.UTF8.GetBytes(AText);
end;

function TCoAPMessage.PayloadStr: string;
begin
  if Length(Payload) = 0 then
    Result := ''
  else
    Result := TEncoding.UTF8.GetString(Payload);
end;

end.
