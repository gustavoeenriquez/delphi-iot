unit CoAP.Codec;

{
  CoAP message serialiser / deserialiser (RFC 7252).

  Wire format:
    ┌──────────────────────────────────────────────────────────┐
    │ Byte 0 │ Ver(2) | T(2) | TKL(4)                         │
    │ Byte 1 │ Code                                            │
    │ Byte 2 │ Message ID high                                 │
    │ Byte 3 │ Message ID low                                  │
    │ …      │ Token (TKL bytes)                               │
    │ …      │ Options (delta-encoded, sorted by number)       │
    │ 0xFF   │ Payload marker (only if payload present)        │
    │ …      │ Payload                                         │
    └──────────────────────────────────────────────────────────┘

  Option encoding (each option header nibble):
    0-12  → value is the nibble itself
    13    → 1 extended byte; actual value = byte + 13
    14    → 2 extended bytes (big-endian); actual value = uint16 + 269
    15    → reserved (0xFF = payload marker when both nibbles are 15)
}

interface

uses
  System.SysUtils,
  System.Generics.Collections,
  System.Generics.Defaults,
  CoAP.Types;

type
  TCoAPCodec = class
  private
    class procedure WriteOptionHeader(var ABuf: TBytes; var APos: Integer;
                                       ADelta, ALen: Integer);
    class function  ReadOptionExt(const AData: TBytes; var APos: Integer;
                                   ANibble: Byte): Integer;
    class procedure EnsureCap(var ABuf: TBytes; APos, AExtra: Integer);
  public
    class function Encode(const AMsg: TCoAPMessage): TBytes;
    class function Decode(const AData: TBytes): TCoAPMessage;

    // ── Convenience builders ──────────────────────────────────────────────
    class function MakeRequest(AType: TCoAPMessageType; ACode: Byte;
                                AMsgID: Word; const AToken: TBytes;
                                const AUriPath: string;
                                const APayload: TBytes = nil;
                                AContentFormat: Integer = -1): TCoAPMessage;

    class function MakePiggybackAck(const ARequest: TCoAPMessage;
                                     ACode: Byte;
                                     const APayload: TBytes = nil;
                                     AContentFormat: Integer = -1): TCoAPMessage;

    class function MakeEmptyAck(const ARequest: TCoAPMessage): TCoAPMessage;
    class function MakeReset(const AMsg: TCoAPMessage): TCoAPMessage;
  end;

implementation

{ TCoAPCodec }

class procedure TCoAPCodec.EnsureCap(var ABuf: TBytes; APos, AExtra: Integer);
begin
  while APos + AExtra > Length(ABuf) do
    SetLength(ABuf, Length(ABuf) + 256);
end;

class procedure TCoAPCodec.WriteOptionHeader(var ABuf: TBytes; var APos: Integer;
                                              ADelta, ALen: Integer);
var
  LDN, LLN: Byte;
begin
  if ADelta < 13      then LDN := ADelta
  else if ADelta < 269 then LDN := 13
  else                      LDN := 14;

  if ALen < 13        then LLN := ALen
  else if ALen < 269  then LLN := 13
  else                     LLN := 14;

  EnsureCap(ABuf, APos, 5);
  ABuf[APos] := (LDN shl 4) or LLN;
  Inc(APos);

  case LDN of
    13: begin ABuf[APos] := ADelta - 13;             Inc(APos); end;
    14: begin
          ABuf[APos]   := ((ADelta - 269) shr 8) and $FF;
          ABuf[APos+1] := (ADelta - 269) and $FF;
          Inc(APos, 2);
        end;
  end;

  case LLN of
    13: begin ABuf[APos] := ALen - 13;               Inc(APos); end;
    14: begin
          ABuf[APos]   := ((ALen - 269) shr 8) and $FF;
          ABuf[APos+1] := (ALen - 269) and $FF;
          Inc(APos, 2);
        end;
  end;
end;

class function TCoAPCodec.ReadOptionExt(const AData: TBytes; var APos: Integer;
                                         ANibble: Byte): Integer;
begin
  case ANibble of
    0..12: Result := ANibble;
    13:    begin Result := AData[APos] + 13;                              Inc(APos); end;
    14:    begin Result := ((AData[APos] shl 8) or AData[APos+1]) + 269; Inc(APos, 2); end;
  else
    raise ECoAPDecodeError.Create('Reserved option nibble 15');
  end;
end;

class function TCoAPCodec.Encode(const AMsg: TCoAPMessage): TBytes;
var
  LBuf:     TBytes;
  LPos:     Integer;
  LTKL:     Integer;
  LOpts:    TArray<TCoAPOption>;
  LPrev:    Integer;
  I:        Integer;
  LOptLen:  Integer;
begin
  SetLength(LBuf, 256);
  LPos := 0;
  LTKL := Length(AMsg.Token);
  if LTKL > 8 then
    raise ECoAPError.Create('Token must be 0-8 bytes');

  // Header
  LBuf[LPos] := ($01 shl 6) or (Ord(AMsg.MessageType) shl 4) or LTKL; Inc(LPos);
  LBuf[LPos] := AMsg.Code;                                              Inc(LPos);
  LBuf[LPos] := (AMsg.MessageID shr 8) and $FF;                        Inc(LPos);
  LBuf[LPos] := AMsg.MessageID and $FF;                                 Inc(LPos);

  // Token
  if LTKL > 0 then
  begin
    EnsureCap(LBuf, LPos, LTKL);
    Move(AMsg.Token[0], LBuf[LPos], LTKL);
    Inc(LPos, LTKL);
  end;

  // Options — sort ascending by number
  LOpts := Copy(AMsg.Options);
  TArray.Sort<TCoAPOption>(LOpts,
    TComparer<TCoAPOption>.Construct(
      function(const A, B: TCoAPOption): Integer
      begin
        Result := Integer(A.Number) - Integer(B.Number);
      end));

  LPrev := 0;
  for I := 0 to High(LOpts) do
  begin
    LOptLen := Length(LOpts[I].Value);
    EnsureCap(LBuf, LPos, 5 + LOptLen);
    WriteOptionHeader(LBuf, LPos, Integer(LOpts[I].Number) - LPrev, LOptLen);
    if LOptLen > 0 then
    begin
      Move(LOpts[I].Value[0], LBuf[LPos], LOptLen);
      Inc(LPos, LOptLen);
    end;
    LPrev := LOpts[I].Number;
  end;

  // Payload
  if Length(AMsg.Payload) > 0 then
  begin
    EnsureCap(LBuf, LPos, 1 + Length(AMsg.Payload));
    LBuf[LPos] := $FF;
    Inc(LPos);
    Move(AMsg.Payload[0], LBuf[LPos], Length(AMsg.Payload));
    Inc(LPos, Length(AMsg.Payload));
  end;

  SetLength(Result, LPos);
  if LPos > 0 then
    Move(LBuf[0], Result[0], LPos);
end;

class function TCoAPCodec.Decode(const AData: TBytes): TCoAPMessage;
var
  LPos:   Integer;
  LB0:    Byte;
  LTKL:   Integer;
  LDN:    Byte;
  LLN:    Byte;
  LDelta: Integer;
  LLen:   Integer;
  LPrev:  Integer;
  LOpt:   TCoAPOption;
  LIdx:   Integer;
begin
  if Length(AData) < 4 then
    raise ECoAPDecodeError.Create('CoAP message too short (< 4 bytes)');

  LPos := 0;
  LB0  := AData[LPos]; Inc(LPos);

  Result.Version     := (LB0 shr 6) and $03;
  Result.MessageType := TCoAPMessageType((LB0 shr 4) and $03);
  LTKL               := LB0 and $0F;

  if Result.Version <> 1 then
    raise ECoAPDecodeError.CreateFmt('Unknown CoAP version %d', [Result.Version]);

  Result.Code      := AData[LPos]; Inc(LPos);
  Result.MessageID := (AData[LPos] shl 8) or AData[LPos+1]; Inc(LPos, 2);

  // Token
  SetLength(Result.Token, LTKL);
  if LTKL > 0 then
  begin
    if LPos + LTKL > Length(AData) then
      raise ECoAPDecodeError.Create('Truncated token');
    Move(AData[LPos], Result.Token[0], LTKL);
    Inc(LPos, LTKL);
  end;

  // Options
  SetLength(Result.Options, 0);
  LPrev := 0;
  while LPos < Length(AData) do
  begin
    if AData[LPos] = $FF then
    begin
      Inc(LPos);  // skip payload marker
      Break;
    end;

    if LPos + 1 > Length(AData) then Break;
    LDN := (AData[LPos] shr 4) and $0F;
    LLN :=  AData[LPos]        and $0F;
    Inc(LPos);

    LDelta := ReadOptionExt(AData, LPos, LDN);
    LLen   := ReadOptionExt(AData, LPos, LLN);

    LOpt.Number := LPrev + LDelta;
    SetLength(LOpt.Value, LLen);
    if LLen > 0 then
    begin
      if LPos + LLen > Length(AData) then
        raise ECoAPDecodeError.Create('Truncated option value');
      Move(AData[LPos], LOpt.Value[0], LLen);
      Inc(LPos, LLen);
    end;

    LIdx := Length(Result.Options);
    SetLength(Result.Options, LIdx + 1);
    Result.Options[LIdx] := LOpt;
    LPrev := LOpt.Number;
  end;

  // Payload
  if LPos < Length(AData) then
  begin
    SetLength(Result.Payload, Length(AData) - LPos);
    Move(AData[LPos], Result.Payload[0], Length(Result.Payload));
  end
  else
    SetLength(Result.Payload, 0);
end;

class function TCoAPCodec.MakeRequest(AType: TCoAPMessageType; ACode: Byte;
                                       AMsgID: Word; const AToken: TBytes;
                                       const AUriPath: string;
                                       const APayload: TBytes;
                                       AContentFormat: Integer): TCoAPMessage;
begin
  Result.Version     := 1;
  Result.MessageType := AType;
  Result.Code        := ACode;
  Result.MessageID   := AMsgID;
  Result.Token       := AToken;
  SetLength(Result.Options, 0);
  Result.Payload     := APayload;
  Result.SetUriPath(AUriPath);
  if AContentFormat >= 0 then
    Result.AddOptionUInt(Word(conContentFormat), AContentFormat);
end;

class function TCoAPCodec.MakePiggybackAck(const ARequest: TCoAPMessage;
                                             ACode: Byte;
                                             const APayload: TBytes;
                                             AContentFormat: Integer): TCoAPMessage;
begin
  Result.Version     := 1;
  Result.MessageType := cmtACK;
  Result.Code        := ACode;
  Result.MessageID   := ARequest.MessageID;
  Result.Token       := ARequest.Token;
  SetLength(Result.Options, 0);
  Result.Payload     := APayload;
  if AContentFormat >= 0 then
    Result.AddOptionUInt(Word(conContentFormat), AContentFormat);
end;

class function TCoAPCodec.MakeEmptyAck(const ARequest: TCoAPMessage): TCoAPMessage;
begin
  Result.Version     := 1;
  Result.MessageType := cmtACK;
  Result.Code        := COAP_EMPTY;
  Result.MessageID   := ARequest.MessageID;
  SetLength(Result.Token, 0);
  SetLength(Result.Options, 0);
  SetLength(Result.Payload, 0);
end;

class function TCoAPCodec.MakeReset(const AMsg: TCoAPMessage): TCoAPMessage;
begin
  Result.Version     := 1;
  Result.MessageType := cmtRST;
  Result.Code        := COAP_EMPTY;
  Result.MessageID   := AMsg.MessageID;
  SetLength(Result.Token, 0);
  SetLength(Result.Options, 0);
  SetLength(Result.Payload, 0);
end;

end.
