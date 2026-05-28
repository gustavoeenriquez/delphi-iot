unit WebSocket.Types;

(*
  WebSocket (RFC 6455) frame codec and handshake helpers.

  Wire format of a WebSocket frame:
    Byte 0:  FIN(1) RSV1(1) RSV2(1) RSV3(1) OPCODE(4)
    Byte 1:  MASK(1) PAYLOAD_LEN(7)
    [Bytes 2-3]  extended length when PAYLOAD_LEN = 126   (big-endian uint16)
    [Bytes 2-9]  extended length when PAYLOAD_LEN = 127   (big-endian uint64)
    [4 bytes]    masking key when MASK = 1
    Payload data, XOR-masked if MASK = 1

  Rules:
    Client -> server  frames MUST be masked (RFC 6455 section 5.1).
    Server -> client  frames MUST NOT be masked.

  Opcodes:
    0  Continuation  payload continues the previous fragmented message
    1  Text          payload is valid UTF-8
    2  Binary        arbitrary bytes
    8  Close         optional 2-byte big-endian status code + UTF-8 reason
    9  Ping          payload echoed verbatim in the Pong response
   10  Pong          echo of a Ping payload

  ReadWSFrame / WriteWSFrame operate directly on a TIdIOHandler and are used
  by both TWebSocketClient's reader thread and the echo server in the test suite.

  WSComputeAccept(key) computes the Sec-WebSocket-Accept value for the opening
  handshake (RFC 6455 section 1.3):
    Base64( SHA-1( key || "258EAFA5-E914-47DA-95CA-C5AB0DC85B11" ) )
*)

interface

uses
  System.SysUtils,
  System.NetEncoding,
  System.Hash,
  IdIOHandler,
  IdGlobal;

type
  EWebSocketError          = class(Exception);
  EWebSocketHandshakeError = class(EWebSocketError);

  TWS_MessageEvent = reference to procedure(const AData: TBytes; AIsText: Boolean);
  TWS_CloseEvent   = reference to procedure(ACode: Word; const AReason: string);
  TWS_ErrorEvent   = reference to procedure(const AMessage: string);

// Read one frame from AIO.  Blocks until a complete frame arrives.
// AOpCode receives the raw opcode (0-10).
// APayload receives the unmasked payload.
// AFin is True when this is the final (or only) frame of the current message.
procedure ReadWSFrame(AIO:      TIdIOHandler;
                      out AOpCode:  Byte;
                      out APayload: TBytes;
                      out AFin:     Boolean);

// Write one frame to AIO.
// AMask = True  ->  generate a random 4-byte masking key (client -> server).
// AMask = False ->  write unmasked (server -> client).
procedure WriteWSFrame(AIO:     TIdIOHandler;
                       AOpCode: Byte;
                       const APayload: TBytes;
                       AFin:    Boolean = True;
                       AMask:   Boolean = True);

// Base64-encode ABytes without line breaks.
function WSBase64Encode(const ABytes: TBytes): string;

// Compute Sec-WebSocket-Accept for the given Sec-WebSocket-Key.
// RFC 6455 test vector: key = 'dGhlIHNhbXBsZSBub25jZQ=='
//                       result = 's3pPLMBiTxaQ9kYGzzhZRbK+xOo='
function WSComputeAccept(const AKey: string): string;

implementation

function WSBase64Encode(const ABytes: TBytes): string;
var
  LEnc: TBase64Encoding;
begin
  LEnc := TBase64Encoding.Create(0);  // 0 chars/line = no line breaks
  try
    Result := LEnc.EncodeBytesToString(ABytes);
  finally
    LEnc.Free;
  end;
end;

function WSComputeAccept(const AKey: string): string;
const
  WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
var
  LInput:  TBytes;
  LHasher: THashSHA1;
begin
  LInput  := TEncoding.ASCII.GetBytes(AKey + WS_GUID);
  LHasher := THashSHA1.Create;
  LHasher.Update(LInput);
  Result  := WSBase64Encode(LHasher.HashAsBytes);
end;

procedure ReadWSFrame(AIO:      TIdIOHandler;
                      out AOpCode:  Byte;
                      out APayload: TBytes;
                      out AFin:     Boolean);
var
  LB0, LB1: Byte;
  LPayLen:  Int64;
  LMask:    Boolean;
  LMaskKey: TIdBytes;
  LExtLen:  TIdBytes;
  LIdPay:   TIdBytes;
  I:        Integer;
begin
  LB0 := AIO.ReadByte;
  LB1 := AIO.ReadByte;

  AFin    := (LB0 and $80) <> 0;
  AOpCode := LB0 and $0F;
  LMask   := (LB1 and $80) <> 0;
  LPayLen := LB1 and $7F;

  if LPayLen = 126 then
  begin
    AIO.ReadBytes(LExtLen, 2, False);
    LPayLen := (Int64(LExtLen[0]) shl 8) or LExtLen[1];
  end
  else if LPayLen = 127 then
  begin
    AIO.ReadBytes(LExtLen, 8, False);
    LPayLen := 0;
    for I := 0 to 7 do
      LPayLen := (LPayLen shl 8) or LExtLen[I];
  end;

  if LMask then
    AIO.ReadBytes(LMaskKey, 4, False);

  SetLength(APayload, LPayLen);
  if LPayLen > 0 then
  begin
    AIO.ReadBytes(LIdPay, LPayLen, False);
    Move(LIdPay[0], APayload[0], LPayLen);
    if LMask then
      for I := 0 to LPayLen - 1 do
        APayload[I] := APayload[I] xor LMaskKey[I mod 4];
  end;
end;

procedure WriteWSFrame(AIO:     TIdIOHandler;
                       AOpCode: Byte;
                       const APayload: TBytes;
                       AFin:    Boolean;
                       AMask:   Boolean);
var
  LHeader:  TIdBytes;
  LMaskKey: array[0..3] of Byte;
  LMasked:  TIdBytes;
  LPayLen:  Int64;
  LHdrLen:  Integer;
  LB0, LB1: Byte;
  I:        Integer;
begin
  LPayLen := Length(APayload);

  LB0 := AOpCode and $0F;
  if AFin then LB0 := LB0 or $80;

  if AMask then
    for I := 0 to 3 do LMaskKey[I] := Random(256);

  if LPayLen < 126 then
  begin
    LB1 := Byte(LPayLen);
    if AMask then LHdrLen := 6 else LHdrLen := 2;
    SetLength(LHeader, LHdrLen);
    LHeader[0] := LB0;
    if AMask then LHeader[1] := LB1 or $80 else LHeader[1] := LB1;
    if AMask then
    begin
      LHeader[2] := LMaskKey[0]; LHeader[3] := LMaskKey[1];
      LHeader[4] := LMaskKey[2]; LHeader[5] := LMaskKey[3];
    end;
  end
  else if LPayLen < 65536 then
  begin
    LB1 := 126;
    if AMask then LHdrLen := 8 else LHdrLen := 4;
    SetLength(LHeader, LHdrLen);
    LHeader[0] := LB0;
    if AMask then LHeader[1] := LB1 or $80 else LHeader[1] := LB1;
    LHeader[2] := (LPayLen shr 8) and $FF;
    LHeader[3] := LPayLen and $FF;
    if AMask then
    begin
      LHeader[4] := LMaskKey[0]; LHeader[5] := LMaskKey[1];
      LHeader[6] := LMaskKey[2]; LHeader[7] := LMaskKey[3];
    end;
  end
  else
  begin
    LB1 := 127;
    if AMask then LHdrLen := 14 else LHdrLen := 10;
    SetLength(LHeader, LHdrLen);
    LHeader[0] := LB0;
    if AMask then LHeader[1] := LB1 or $80 else LHeader[1] := LB1;
    for I := 0 to 7 do
      LHeader[2 + I] := (LPayLen shr (56 - I * 8)) and $FF;
    if AMask then
    begin
      LHeader[10] := LMaskKey[0]; LHeader[11] := LMaskKey[1];
      LHeader[12] := LMaskKey[2]; LHeader[13] := LMaskKey[3];
    end;
  end;

  AIO.Write(LHeader);

  if LPayLen > 0 then
  begin
    if AMask then
    begin
      SetLength(LMasked, LPayLen);
      for I := 0 to LPayLen - 1 do
        LMasked[I] := APayload[I] xor LMaskKey[I mod 4];
      AIO.Write(LMasked);
    end
    else
    begin
      var LIdPay: TIdBytes;
      SetLength(LIdPay, LPayLen);
      Move(APayload[0], LIdPay[0], LPayLen);
      AIO.Write(LIdPay);
    end;
  end;
end;

end.
