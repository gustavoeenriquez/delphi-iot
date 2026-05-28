unit AMQP.Frames;

(*
  AMQP 1.0 frame codec and performative encode / decode.

  Frame layout: SIZE(4) + DOFF(1) + TYPE(1) + CHANNEL(2) + PAYLOAD
    DOFF = data offset in 4-byte words; 2 = 8-byte header, no extended header.
    TYPE = 0x00 AMQP frame, 0x01 SASL frame.

  Performative descriptors (ulong code in described type):
    0x10 Open  0x11 Begin  0x12 Attach  0x13 Flow  0x14 Transfer
    0x15 Disposition  0x16 Detach  0x17 End  0x18 Close
  SASL:
    0x40 SaslMechanisms  0x41 SaslInit  0x44 SaslOutcome
  Message sections:
    0x70 Header  0x73 Properties  0x74 ApplicationProperties
    0x75 Data    0x77 AmqpValue
*)

interface

uses
  System.SysUtils, System.Generics.Collections,
  AMQP.Types;

const
  AMQP_FRAME_AMQP  = Byte($00);
  AMQP_FRAME_SASL  = Byte($01);

  AMQP_PERF_OPEN        = UInt64($10);
  AMQP_PERF_BEGIN       = UInt64($11);
  AMQP_PERF_ATTACH      = UInt64($12);
  AMQP_PERF_FLOW        = UInt64($13);
  AMQP_PERF_TRANSFER    = UInt64($14);
  AMQP_PERF_DISPOSITION = UInt64($15);
  AMQP_PERF_DETACH      = UInt64($16);
  AMQP_PERF_END         = UInt64($17);
  AMQP_PERF_CLOSE       = UInt64($18);

  AMQP_SASL_MECHANISMS  = UInt64($40);
  AMQP_SASL_INIT        = UInt64($41);
  AMQP_SASL_OUTCOME     = UInt64($44);

  AMQP_SECTION_HEADER   = UInt64($70);
  AMQP_SECTION_PROPS    = UInt64($73);
  AMQP_SECTION_APPPROPS = UInt64($74);
  AMQP_SECTION_DATA     = UInt64($75);
  AMQP_SECTION_VALUE    = UInt64($77);

  AMQP_DESC_SOURCE      = UInt64($28);
  AMQP_DESC_TARGET      = UInt64($29);
  AMQP_DESC_ACCEPTED    = UInt64($24);

  AMQP_ROLE_SENDER   = False;
  AMQP_ROLE_RECEIVER = True;

  AMQP_SND_UNSETTLED = Byte(0);
  AMQP_SND_SETTLED   = Byte(1);
  AMQP_SND_MIXED     = Byte(2);
  AMQP_RCV_FIRST     = Byte(0);
  AMQP_RCV_SECOND    = Byte(1);

type
  TAMQPFrame = record
    FrameType: Byte;
    Channel:   Word;
    Payload:   TBytes;
  end;

  TAMQPOpen = record
    ContainerID:   string;
    Hostname:      string;
    MaxFrameSize:  Cardinal;
    ChannelMax:    Word;
    IdleTimeoutMs: Cardinal;
  end;

  TAMQPBegin = record
    RemoteChannel:  Word;
    NextOutgoingID: Cardinal;
    IncomingWindow: Cardinal;
    OutgoingWindow: Cardinal;
    HandleMax:      Cardinal;
  end;

  TAMQPAttach = record
    Name:              string;
    Handle:            Cardinal;
    Role:              Boolean;  // False=sender, True=receiver
    SndSettle:         Byte;
    RcvSettle:         Byte;
    Source:            string;
    Target:            string;
    InitDeliveryCount: Cardinal;
  end;

  TAMQPTransfer = record
    Handle:      Cardinal;
    DeliveryID:  Cardinal;
    DeliveryTag: TBytes;
    Settled:     Boolean;
    More:        Boolean;
  end;

  TAMQPDisposition = record
    Role:    Boolean;
    First:   Cardinal;
    Last:    Cardinal;
    Settled: Boolean;
  end;

  TAMQPFlow = record
    NextIncomingID: Cardinal;
    IncomingWindow: Cardinal;
    NextOutgoingID: Cardinal;
    OutgoingWindow: Cardinal;
    Handle:         Cardinal;
    DeliveryCount:  Cardinal;
    LinkCredit:     Cardinal;
  end;

  TAMQPDetach = record
    Handle: Cardinal;
    Closed: Boolean;
  end;

// ── Protocol header ────────────────────────────────────────────────────────
function  AMQPProtoHeader(ASASL: Boolean = False): TBytes;
function  IsAMQPProtoHeader(const B: TBytes; ASASL: Boolean = False): Boolean;

// ── Frame encode / decode ──────────────────────────────────────────────────
function  EncodeAMQPFrame(AChannel: Word; const APayload: TBytes): TBytes;
function  EncodeSASLFrame(const APayload: TBytes): TBytes;
function  EncodeHeartbeat: TBytes;
function  DecodeFrame(const B: TBytes; var O: Integer): TAMQPFrame;

// ── Performative code ──────────────────────────────────────────────────────
// Returns the ulong descriptor code from an encoded performative payload.
function  GetPerfCode(const APayload: TBytes): UInt64;
// Returns byte offset where the performative encoding ends (= start of message sections).
function  GetPerfSize(const APayload: TBytes): Integer;

// ── Encode performatives ───────────────────────────────────────────────────
function  EncodeOpen(const A: TAMQPOpen): TBytes;
function  EncodeBegin(const A: TAMQPBegin): TBytes;
function  EncodeAttach(const A: TAMQPAttach): TBytes;
function  EncodeFlow(const A: TAMQPFlow): TBytes;
function  EncodeTransfer(const A: TAMQPTransfer): TBytes;
function  EncodeDisposition(const A: TAMQPDisposition): TBytes;
function  EncodeDetach(const A: TAMQPDetach): TBytes;
function  EncodeEnd: TBytes;
function  EncodeClose: TBytes;
function  EncodeSaslInit(const AMech: string; const AResp: TBytes): TBytes;
function  EncodeSaslMechanisms(const AMechs: array of string): TBytes;
function  EncodeSaslOutcome(ACode: Byte): TBytes;

// ── Encode message sections ────────────────────────────────────────────────
function  EncodeDataSection(const AData: TBytes): TBytes;
function  EncodeAmqpValueSection(AVal: TAMQPValue): TBytes;

// ── Decode performatives ───────────────────────────────────────────────────
function  DecodeOpen(const B: TBytes): TAMQPOpen;
function  DecodeBegin(const B: TBytes): TAMQPBegin;
function  DecodeAttach(const B: TBytes): TAMQPAttach;
function  DecodeTransfer(const B: TBytes): TAMQPTransfer;
function  DecodeFlow(const B: TBytes): TAMQPFlow;
function  DecodeDisposition(const B: TBytes): TAMQPDisposition;
function  DecodeDetach(const B: TBytes): TAMQPDetach;
function  DecodeSaslMechanisms(const B: TBytes): TArray<string>;
function  DecodeSaslOutcome(const B: TBytes): Byte;

// Decode data section payload from a raw message byte array
function  DecodeDataSection(const B: TBytes): TBytes;

implementation

// ── Protocol header ────────────────────────────────────────────────────────

function AMQPProtoHeader(ASASL: Boolean): TBytes;
begin
  SetLength(Result, 8);
  Result[0] := Ord('A'); Result[1] := Ord('M');
  Result[2] := Ord('Q'); Result[3] := Ord('P');
  if ASASL then Result[4] := 3 else Result[4] := 0;
  Result[5] := 1; Result[6] := 0; Result[7] := 0;
end;

function IsAMQPProtoHeader(const B: TBytes; ASASL: Boolean): Boolean;
var ExpID: Byte;
begin
  if Length(B) < 8 then Exit(False);
  if ASASL then ExpID := 3 else ExpID := 0;
  Result := (B[0] = Ord('A')) and (B[1] = Ord('M')) and
            (B[2] = Ord('Q')) and (B[3] = Ord('P')) and
            (B[4] = ExpID)    and (B[5] = 1);
end;

// ── Frame encode ───────────────────────────────────────────────────────────

function EncodeAMQPFrame(AChannel: Word; const APayload: TBytes): TBytes;
var LSize: Cardinal;
begin
  LSize := 8 + Cardinal(Length(APayload));
  SetLength(Result, LSize);
  Result[0] := (LSize shr 24) and $FF;
  Result[1] := (LSize shr 16) and $FF;
  Result[2] := (LSize shr 8)  and $FF;
  Result[3] :=  LSize and $FF;
  Result[4] := 2;
  Result[5] := AMQP_FRAME_AMQP;
  Result[6] := (AChannel shr 8) and $FF;
  Result[7] :=  AChannel and $FF;
  if Length(APayload) > 0 then Move(APayload[0], Result[8], Length(APayload));
end;

function EncodeSASLFrame(const APayload: TBytes): TBytes;
var LSize: Cardinal;
begin
  LSize := 8 + Cardinal(Length(APayload));
  SetLength(Result, LSize);
  Result[0] := (LSize shr 24) and $FF;
  Result[1] := (LSize shr 16) and $FF;
  Result[2] := (LSize shr 8)  and $FF;
  Result[3] :=  LSize and $FF;
  Result[4] := 2;
  Result[5] := AMQP_FRAME_SASL;
  Result[6] := 0; Result[7] := 0;
  if Length(APayload) > 0 then Move(APayload[0], Result[8], Length(APayload));
end;

function EncodeHeartbeat: TBytes;
begin
  SetLength(Result, 8);
  Result[0] := 0; Result[1] := 0; Result[2] := 0; Result[3] := 8;
  Result[4] := 2; Result[5] := AMQP_FRAME_AMQP;
  Result[6] := 0; Result[7] := 0;
end;

function DecodeFrame(const B: TBytes; var O: Integer): TAMQPFrame;
var LSize: Cardinal; LDOff, LHdr, LPay: Integer;
begin
  if O + 8 > Length(B) then
    raise Exception.Create('AMQP frame too short');
  LSize := (Cardinal(B[O]) shl 24) or (Cardinal(B[O+1]) shl 16) or
           (Cardinal(B[O+2]) shl 8) or B[O+3];
  LDOff            := B[O+4];
  Result.FrameType := B[O+5];
  Result.Channel   := (Word(B[O+6]) shl 8) or B[O+7];
  LHdr := LDOff * 4;
  LPay := Integer(LSize) - LHdr;
  SetLength(Result.Payload, LPay);
  if LPay > 0 then Move(B[O + LHdr], Result.Payload[0], LPay);
  Inc(O, LSize);
end;

// ── Performative code / size ───────────────────────────────────────────────

function GetPerfCode(const APayload: TBytes): UInt64;
var O: Integer; LV: TAMQPValue;
begin
  Result := 0;
  if Length(APayload) = 0 then Exit;
  O  := 0;
  LV := AMQPDecode(APayload, O);
  try
    if LV.Kind <> akDescribed then Exit;
    if LV.Descriptor = nil then Exit;
    case LV.Descriptor.Kind of
      akULong: Result := LV.Descriptor.ULongVal;
      akUInt:  Result := LV.Descriptor.UIntVal;
    end;
  finally
    LV.Free;
  end;
end;

function GetPerfSize(const APayload: TBytes): Integer;
var O: Integer; LV: TAMQPValue;
begin
  O  := 0;
  LV := AMQPDecode(APayload, O);
  LV.Free;
  Result := O;
end;

// ── Internal helper: encode described list performative ────────────────────

procedure EncDL(var B: TBytes; ACode: UInt64; const AItems: array of TAMQPValue);
var LDesc: TAMQPValue;
begin
  AppU8(B, $00);
  LDesc := TAMQPValue.ULong_(ACode);
  AMQPEncode(B, LDesc);
  LDesc.Free;
  AMQPEncodeList(B, AItems);
end;

// ── Encode performatives ───────────────────────────────────────────────────

function EncodeOpen(const A: TAMQPOpen): TBytes;
var F0, F1, F2, F3, F4: TAMQPValue;
begin
  F0 := TAMQPValue.Str_(A.ContainerID);
  F1 := TAMQPValue.Str_(A.Hostname);
  F2 := TAMQPValue.UInt_(A.MaxFrameSize);
  F3 := TAMQPValue.UShort_(A.ChannelMax);
  F4 := TAMQPValue.UInt_(A.IdleTimeoutMs);
  Result := nil;
  EncDL(Result, AMQP_PERF_OPEN, [F0, F1, F2, F3, F4]);
  F0.Free; F1.Free; F2.Free; F3.Free; F4.Free;
end;

function EncodeBegin(const A: TAMQPBegin): TBytes;
var F0, F1, F2, F3, F4: TAMQPValue;
begin
  if A.RemoteChannel > 0 then F0 := TAMQPValue.UShort_(A.RemoteChannel)
  else                         F0 := TAMQPValue.Null_;
  F1 := TAMQPValue.UInt_(A.NextOutgoingID);
  F2 := TAMQPValue.UInt_(A.IncomingWindow);
  F3 := TAMQPValue.UInt_(A.OutgoingWindow);
  F4 := TAMQPValue.UInt_(A.HandleMax);
  Result := nil;
  EncDL(Result, AMQP_PERF_BEGIN, [F0, F1, F2, F3, F4]);
  F0.Free; F1.Free; F2.Free; F3.Free; F4.Free;
end;

// Build source/target described terminus
function BuildTerminus(ADescCode: UInt64; const AAddress: string): TAMQPValue;
var LList: TAMQPValue;
begin
  if AAddress = '' then Exit(TAMQPValue.Null_);
  LList := TAMQPValue.NewList;
  LList.Items.Add(TAMQPValue.Str_(AAddress));
  Result := TAMQPValue.Create(akDescribed);
  Result.Descriptor := TAMQPValue.ULong_(ADescCode);
  Result.Payload    := LList;
end;

function EncodeAttach(const A: TAMQPAttach): TBytes;
var F0, F1, F2, F3, F4, F5, F6, F7, F8: TAMQPValue;
begin
  F0 := TAMQPValue.Str_(A.Name);
  F1 := TAMQPValue.UInt_(A.Handle);
  F2 := TAMQPValue.Bool_(A.Role);
  F3 := TAMQPValue.UByte_(A.SndSettle);
  F4 := TAMQPValue.UByte_(A.RcvSettle);
  F5 := BuildTerminus(AMQP_DESC_SOURCE, A.Source);
  F6 := BuildTerminus(AMQP_DESC_TARGET, A.Target);
  F7 := TAMQPValue.Null_;  // unsettled
  F8 := TAMQPValue.UInt_(A.InitDeliveryCount);
  Result := nil;
  EncDL(Result, AMQP_PERF_ATTACH, [F0, F1, F2, F3, F4, F5, F6, F7, F8]);
  F0.Free; F1.Free; F2.Free; F3.Free; F4.Free;
  F5.Free; F6.Free; F7.Free; F8.Free;
end;

function EncodeFlow(const A: TAMQPFlow): TBytes;
var F0, F1, F2, F3, F4, F5, F6: TAMQPValue;
begin
  F0 := TAMQPValue.UInt_(A.NextIncomingID);
  F1 := TAMQPValue.UInt_(A.IncomingWindow);
  F2 := TAMQPValue.UInt_(A.NextOutgoingID);
  F3 := TAMQPValue.UInt_(A.OutgoingWindow);
  F4 := TAMQPValue.UInt_(A.Handle);
  F5 := TAMQPValue.UInt_(A.DeliveryCount);
  F6 := TAMQPValue.UInt_(A.LinkCredit);
  Result := nil;
  EncDL(Result, AMQP_PERF_FLOW, [F0, F1, F2, F3, F4, F5, F6]);
  F0.Free; F1.Free; F2.Free; F3.Free; F4.Free; F5.Free; F6.Free;
end;

function EncodeTransfer(const A: TAMQPTransfer): TBytes;
var F0, F1, F2, F3, F4: TAMQPValue;
begin
  F0 := TAMQPValue.UInt_(A.Handle);
  F1 := TAMQPValue.UInt_(A.DeliveryID);
  F2 := TAMQPValue.Bin_(A.DeliveryTag);
  F3 := TAMQPValue.Null_;             // message-format (null = 0)
  F4 := TAMQPValue.Bool_(A.Settled);
  Result := nil;
  EncDL(Result, AMQP_PERF_TRANSFER, [F0, F1, F2, F3, F4]);
  F0.Free; F1.Free; F2.Free; F3.Free; F4.Free;
end;

function EncodeDisposition(const A: TAMQPDisposition): TBytes;
var F0, F1, F2, F3, F4: TAMQPValue; LAccepted: TAMQPValue;
begin
  F0 := TAMQPValue.Bool_(A.Role);
  F1 := TAMQPValue.UInt_(A.First);
  F2 := TAMQPValue.UInt_(A.Last);
  F3 := TAMQPValue.Bool_(A.Settled);
  LAccepted := TAMQPValue.NewList;
  F4 := TAMQPValue.Create(akDescribed);
  F4.Descriptor := TAMQPValue.ULong_(AMQP_DESC_ACCEPTED);
  F4.Payload    := LAccepted;
  Result := nil;
  EncDL(Result, AMQP_PERF_DISPOSITION, [F0, F1, F2, F3, F4]);
  F0.Free; F1.Free; F2.Free; F3.Free; F4.Free;
end;

function EncodeDetach(const A: TAMQPDetach): TBytes;
var F0, F1: TAMQPValue;
begin
  F0 := TAMQPValue.UInt_(A.Handle);
  F1 := TAMQPValue.Bool_(A.Closed);
  Result := nil;
  EncDL(Result, AMQP_PERF_DETACH, [F0, F1]);
  F0.Free; F1.Free;
end;

function EncodeEnd: TBytes;
var LDesc: TAMQPValue;
begin
  Result := nil;
  AppU8(Result, $00);
  LDesc := TAMQPValue.ULong_(AMQP_PERF_END);
  AMQPEncode(Result, LDesc);
  LDesc.Free;
  AppU8(Result, $45); // list0
end;

function EncodeClose: TBytes;
var LDesc: TAMQPValue;
begin
  Result := nil;
  AppU8(Result, $00);
  LDesc := TAMQPValue.ULong_(AMQP_PERF_CLOSE);
  AMQPEncode(Result, LDesc);
  LDesc.Free;
  AppU8(Result, $45); // list0
end;

function EncodeSaslInit(const AMech: string; const AResp: TBytes): TBytes;
var F0, F1, F2: TAMQPValue;
begin
  F0 := TAMQPValue.Sym_(AMech);
  F1 := TAMQPValue.Bin_(AResp);
  F2 := TAMQPValue.Null_;  // hostname
  Result := nil;
  EncDL(Result, AMQP_SASL_INIT, [F0, F1, F2]);
  F0.Free; F1.Free; F2.Free;
end;

function EncodeSaslMechanisms(const AMechs: array of string): TBytes;
var
  F0: TAMQPValue;
  I:  Integer;
begin
  F0 := TAMQPValue.NewList;
  for I := 0 to High(AMechs) do
    F0.Items.Add(TAMQPValue.Sym_(AMechs[I]));
  Result := nil;
  EncDL(Result, AMQP_SASL_MECHANISMS, [F0]);
  F0.Free;
end;

function EncodeSaslOutcome(ACode: Byte): TBytes;
var F0: TAMQPValue;
begin
  F0 := TAMQPValue.UByte_(ACode);
  Result := nil;
  EncDL(Result, AMQP_SASL_OUTCOME, [F0]);
  F0.Free;
end;

function EncodeDataSection(const AData: TBytes): TBytes;
var LBin, LDesc: TAMQPValue;
begin
  LBin  := TAMQPValue.Bin_(AData);
  LDesc := TAMQPValue.ULong_(AMQP_SECTION_DATA);
  Result := nil;
  AppU8(Result, $00);
  AMQPEncode(Result, LDesc);
  AMQPEncode(Result, LBin);
  LBin.Free; LDesc.Free;
end;

function EncodeAmqpValueSection(AVal: TAMQPValue): TBytes;
var LDesc: TAMQPValue;
begin
  LDesc := TAMQPValue.ULong_(AMQP_SECTION_VALUE);
  Result := nil;
  AppU8(Result, $00);
  AMQPEncode(Result, LDesc);
  AMQPEncode(Result, AVal);
  LDesc.Free;
end;

// ── Decode performatives ───────────────────────────────────────────────────

function DecodeOpen(const B: TBytes): TAMQPOpen;
var O: Integer; LV: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.ContainerID   := ListStr(LV, 0);
    Result.Hostname      := ListStr(LV, 1);
    Result.MaxFrameSize  := ListUInt(LV, 2);
    if Result.MaxFrameSize = 0 then Result.MaxFrameSize := $FFFFFFFF;
    Result.ChannelMax    := ListWord(LV, 3);
    Result.IdleTimeoutMs := ListUInt(LV, 4);
  finally
    LV.Free;
  end;
end;

function DecodeBegin(const B: TBytes): TAMQPBegin;
var O: Integer; LV: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.RemoteChannel  := ListWord(LV, 0);
    Result.NextOutgoingID := ListUInt(LV, 1);
    Result.IncomingWindow := ListUInt(LV, 2);
    Result.OutgoingWindow := ListUInt(LV, 3);
    Result.HandleMax      := ListUInt(LV, 4);
  finally
    LV.Free;
  end;
end;

function DecodeAttach(const B: TBytes): TAMQPAttach;
var
  O: Integer;
  LV, LSrc, LTgt: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.Name      := ListStr(LV, 0);
    Result.Handle    := ListUInt(LV, 1);
    Result.Role      := ListBool(LV, 2);
    Result.SndSettle := Byte(ListULong(LV, 3));
    Result.RcvSettle := Byte(ListULong(LV, 4));
    // Source (field 5): described terminus
    LSrc := ListItem(LV, 5);
    if (LSrc <> nil) and (LSrc.Kind = akDescribed) and (LSrc.Payload <> nil) then
      Result.Source := ListStr(LSrc.Payload, 0)
    else
      Result.Source := '';
    // Target (field 6)
    LTgt := ListItem(LV, 6);
    if (LTgt <> nil) and (LTgt.Kind = akDescribed) and (LTgt.Payload <> nil) then
      Result.Target := ListStr(LTgt.Payload, 0)
    else
      Result.Target := '';
    Result.InitDeliveryCount := ListUInt(LV, 8);
  finally
    LV.Free;
  end;
end;

function DecodeTransfer(const B: TBytes): TAMQPTransfer;
var O: Integer; LV: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.Handle      := ListUInt(LV, 0);
    Result.DeliveryID  := ListUInt(LV, 1);
    Result.DeliveryTag := ListBin(LV, 2);
    Result.Settled     := ListBool(LV, 4);
    Result.More        := ListBool(LV, 5);
  finally
    LV.Free;
  end;
end;

function DecodeFlow(const B: TBytes): TAMQPFlow;
var O: Integer; LV: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.NextIncomingID := ListUInt(LV, 0);
    Result.IncomingWindow := ListUInt(LV, 1);
    Result.NextOutgoingID := ListUInt(LV, 2);
    Result.OutgoingWindow := ListUInt(LV, 3);
    Result.Handle         := ListUInt(LV, 4);
    Result.DeliveryCount  := ListUInt(LV, 5);
    Result.LinkCredit     := ListUInt(LV, 6);
  finally
    LV.Free;
  end;
end;

function DecodeDisposition(const B: TBytes): TAMQPDisposition;
var O: Integer; LV: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.Role    := ListBool(LV, 0);
    Result.First   := ListUInt(LV, 1);
    Result.Last    := ListUInt(LV, 2);
    Result.Settled := ListBool(LV, 3);
  finally
    LV.Free;
  end;
end;

function DecodeDetach(const B: TBytes): TAMQPDetach;
var O: Integer; LV: TAMQPValue;
begin
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result.Handle := ListUInt(LV, 0);
    Result.Closed := ListBool(LV, 1);
  finally
    LV.Free;
  end;
end;

function DecodeSaslMechanisms(const B: TBytes): TArray<string>;
var
  O: Integer;
  LV, LList: TAMQPValue;
  I: Integer;
begin
  Result := nil;
  O := 0;
  LV := AMQPDecode(B, O);
  try
    LList := ListItem(LV, 0);
    if (LList <> nil) and (LList.Kind = akList) then begin
      SetLength(Result, LList.Items.Count);
      for I := 0 to LList.Items.Count - 1 do begin
        var LItem := LList.Items[I];
        if LItem.Kind = akSymbol then Result[I] := LItem.SymVal
        else if LItem.Kind = akString then Result[I] := LItem.StrVal;
      end;
    end;
  finally
    LV.Free;
  end;
end;

function DecodeSaslOutcome(const B: TBytes): Byte;
var O: Integer; LV: TAMQPValue;
begin
  Result := $FF;
  O := 0;
  LV := AMQPDecode(B, O);
  try
    Result := Byte(ListULong(LV, 0));
  finally
    LV.Free;
  end;
end;

function DecodeDataSection(const B: TBytes): TBytes;
var
  O: Integer;
  LV: TAMQPValue;
begin
  Result := nil;
  if Length(B) = 0 then Exit;
  O := 0;
  try
    LV := AMQPDecode(B, O);
    try
      if (LV.Kind = akDescribed) and (LV.Payload <> nil) and
         (LV.Payload.Kind = akBinary) then
        Result := LV.Payload.BinVal;
    finally
      LV.Free;
    end;
  except
  end;
end;

end.
