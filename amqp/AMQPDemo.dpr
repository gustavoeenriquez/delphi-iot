program AMQPDemo;

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Generics.Collections,
  IdTCPServer,
  IdContext,
  IdGlobal,
  IdIOHandler,
  AMQP.Types in 'AMQP.Types.pas',
  AMQP.Frames in 'AMQP.Frames.pas',
  AMQP.Client in 'AMQP.Client.pas';

// ── Test helpers ────────────────────────────────────────────────────────────

var
  GPass: Integer = 0;
  GFail: Integer = 0;

procedure Check(ACond: Boolean; const AName: string);
begin
  if ACond then begin
    Inc(GPass);
    WriteLn('  PASS  ', AName);
  end else begin
    Inc(GFail);
    WriteLn('  FAIL  ', AName);
  end;
  Flush(Output);
end;

function BytesToHex(const B: TBytes): string;
var I: Integer;
begin
  Result := '';
  for I := 0 to High(B) do
    Result := Result + IntToHex(B[I], 2);
end;

function HexToBytes(const S: string): TBytes;
var I: Integer;
begin
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do
    Result[I] := StrToInt('$' + Copy(S, I*2+1, 2));
end;

// ── Mock AMQP server ────────────────────────────────────────────────────────

type
  TMockServer = class
  private
    FServer:    TIdTCPServer;
    FPort:      Integer;
    FEchoMsg:   Boolean;  // echo received transfers back as a new transfer
    FMsgCount:  Integer;
    FMsgLock:   TCriticalSection;
    procedure OnExecute(AContext: TIdContext);
    function  ReadFrame(AContext: TIdContext; out AFrame: TAMQPFrame): Boolean;
    procedure SendBytes(AContext: TIdContext; const B: TBytes);
  public
    constructor Create(APort: Integer; AEchoMsg: Boolean = False);
    destructor  Destroy; override;
    function    MsgCount: Integer;
  end;

constructor TMockServer.Create(APort: Integer; AEchoMsg: Boolean);
begin
  inherited Create;
  FPort      := APort;
  FEchoMsg   := AEchoMsg;
  FMsgLock   := TCriticalSection.Create;
  FServer    := TIdTCPServer.Create(nil);
  FServer.DefaultPort := APort;
  FServer.OnExecute   := OnExecute;
  FServer.Active      := True;
end;

destructor TMockServer.Destroy;
begin
  FServer.Active := False;
  FServer.Free;
  FMsgLock.Free;
  inherited;
end;

function TMockServer.MsgCount: Integer;
begin
  FMsgLock.Enter; try Result := FMsgCount; finally FMsgLock.Leave; end;
end;

procedure TMockServer.SendBytes(AContext: TIdContext; const B: TBytes);
var LId: TIdBytes;
begin
  if Length(B) = 0 then Exit;
  SetLength(LId, Length(B));
  Move(B[0], LId[0], Length(B));
  AContext.Connection.IOHandler.Write(LId);
end;

function TMockServer.ReadFrame(AContext: TIdContext; out AFrame: TAMQPFrame): Boolean;
var
  LHdr:  TIdBytes;
  LRest: TIdBytes;
  LAll:  TBytes;
  LSize: Cardinal;
  O:     Integer;
begin
  Result := False;
  try
    AContext.Connection.IOHandler.ReadBytes(LHdr, 4, False);
    LSize := (Cardinal(LHdr[0]) shl 24) or (Cardinal(LHdr[1]) shl 16) or
             (Cardinal(LHdr[2]) shl 8) or LHdr[3];
    if LSize < 8 then Exit;
    AContext.Connection.IOHandler.ReadBytes(LRest, Integer(LSize) - 4, False);
    SetLength(LAll, LSize);
    Move(LHdr[0], LAll[0], 4);
    if LSize > 4 then Move(LRest[0], LAll[4], LSize - 4);
    O := 0;
    AFrame := DecodeFrame(LAll, O);
    Result := True;
  except
  end;
end;

procedure TMockServer.OnExecute(AContext: TIdContext);
var
  LHdr:     TIdBytes;
  LFrame:   TAMQPFrame;
  LCode:    UInt64;
  LChannel: Word;
  // echo transfer state
  LReceiverHandle: Cardinal;
  LHasReceiver: Boolean;
  LDeliveryID: Cardinal;
begin
  LHasReceiver     := False;
  LReceiverHandle  := 0;
  LDeliveryID      := 0;
  LChannel         := 0;
  try
    // Read 8-byte AMQP header
    AContext.Connection.IOHandler.ReadBytes(LHdr, 8, False);
    // Echo AMQP header back
    SendBytes(AContext, AMQPProtoHeader(False));

    while AContext.Connection.Connected do begin
      if not ReadFrame(AContext, LFrame) then Break;
      if LFrame.FrameType = AMQP_FRAME_SASL then Continue; // shouldn't happen here

      if Length(LFrame.Payload) = 0 then begin
        // Heartbeat — echo back
        SendBytes(AContext, EncodeHeartbeat);
        Continue;
      end;

      LCode    := GetPerfCode(LFrame.Payload);
      LChannel := LFrame.Channel;

      case LCode of
        AMQP_PERF_OPEN: begin
          var A: TAMQPOpen;
          A.ContainerID   := 'mock-server';
          A.Hostname      := '';
          A.MaxFrameSize  := 65536;
          A.ChannelMax    := 255;
          A.IdleTimeoutMs := 0;
          SendBytes(AContext, EncodeAMQPFrame(LChannel, EncodeOpen(A)));
        end;

        AMQP_PERF_BEGIN: begin
          var B: TAMQPBegin;
          B.RemoteChannel  := LChannel;
          B.NextOutgoingID := 0;
          B.IncomingWindow := $7FFFFFFF;
          B.OutgoingWindow := $7FFFFFFF;
          B.HandleMax      := 4294967295;
          SendBytes(AContext, EncodeAMQPFrame(LChannel, EncodeBegin(B)));
        end;

        AMQP_PERF_ATTACH: begin
          var AR := DecodeAttach(LFrame.Payload);
          var Echo: TAMQPAttach;
          Echo.Name              := AR.Name;
          Echo.Handle            := AR.Handle;
          Echo.Role              := not AR.Role; // swap: if client is sender, server is receiver
          Echo.SndSettle         := AR.SndSettle;
          Echo.RcvSettle         := AR.RcvSettle;
          Echo.Source            := AR.Source;
          Echo.Target            := AR.Target;
          Echo.InitDeliveryCount := 0;
          // Track receiver link for echo mode
          if AR.Role = AMQP_ROLE_RECEIVER then begin
            LHasReceiver    := True;
            LReceiverHandle := AR.Handle;
          end;
          SendBytes(AContext, EncodeAMQPFrame(LChannel, EncodeAttach(Echo)));
        end;

        AMQP_PERF_FLOW: begin
          // If we have a receiver link and echo mode, send a test Transfer
          if FEchoMsg and LHasReceiver then begin
            var T: TAMQPTransfer;
            var LTag: TBytes;
            SetLength(LTag, 1);
            LTag[0] := 1;
            T.Handle      := LReceiverHandle;
            T.DeliveryID  := LDeliveryID; Inc(LDeliveryID);
            T.DeliveryTag := LTag;
            T.Settled     := True;
            T.More        := False;
            var LData := TEncoding.UTF8.GetBytes('hello from server');
            var LPerf := EncodeTransfer(T);
            var LSect := EncodeDataSection(LData);
            var LPay:  TBytes;
            SetLength(LPay, Length(LPerf) + Length(LSect));
            Move(LPerf[0], LPay[0], Length(LPerf));
            Move(LSect[0], LPay[Length(LPerf)], Length(LSect));
            SendBytes(AContext, EncodeAMQPFrame(LChannel, LPay));
          end;
        end;

        AMQP_PERF_TRANSFER: begin
          var TR := DecodeTransfer(LFrame.Payload);
          FMsgLock.Enter; try Inc(FMsgCount); finally FMsgLock.Leave; end;
          // Send Disposition (settled=true, accepted)
          if not TR.Settled then begin
            var D: TAMQPDisposition;
            D.Role    := AMQP_ROLE_RECEIVER;
            D.First   := TR.DeliveryID;
            D.Last    := TR.DeliveryID;
            D.Settled := True;
            SendBytes(AContext, EncodeAMQPFrame(LChannel, EncodeDisposition(D)));
          end;
        end;

        AMQP_PERF_DETACH: begin
          var DR := DecodeDetach(LFrame.Payload);
          var Resp: TAMQPDetach;
          Resp.Handle := DR.Handle;
          Resp.Closed := True;
          SendBytes(AContext, EncodeAMQPFrame(LChannel, EncodeDetach(Resp)));
        end;

        AMQP_PERF_END: begin
          SendBytes(AContext, EncodeAMQPFrame(LChannel, EncodeEnd));
        end;

        AMQP_PERF_CLOSE: begin
          SendBytes(AContext, EncodeAMQPFrame(0, EncodeClose));
          Break;
        end;
      end;
    end;
  except
  end;
  try AContext.Connection.Disconnect; except end;
end;

// ── TestTypeCodec ──────────────────────────────────────────────────────────

procedure TestTypeCodec;
var
  B:  TBytes;
  V:  TAMQPValue;
  O:  Integer;
begin
  WriteLn('TestTypeCodec');

  // 1. Null → 0x40
  B := nil; V := TAMQPValue.Null_; AMQPEncode(B, V); V.Free;
  Check((Length(B) = 1) and (B[0] = $40), 'Null encodes to $40');

  // 2. Bool true → 0x41
  B := nil; V := TAMQPValue.Bool_(True); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 1) and (B[0] = $41), 'Bool true → $41');

  // 3. Bool false → 0x42
  B := nil; V := TAMQPValue.Bool_(False); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 1) and (B[0] = $42), 'Bool false → $42');

  // 4. UByte 0x7E → $50 $7E
  B := nil; V := TAMQPValue.UByte_($7E); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 2) and (B[0] = $50) and (B[1] = $7E), 'UByte $7E');

  // 5. UShort 0x1234 → $60 $12 $34
  B := nil; V := TAMQPValue.UShort_($1234); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 3) and (B[0] = $60) and (B[1] = $12) and (B[2] = $34), 'UShort $1234');

  // 6. UInt 0 → $43 (compact zero)
  B := nil; V := TAMQPValue.UInt_(0); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 1) and (B[0] = $43), 'UInt 0 compact');

  // 7. UInt 200 → $52 $C8 (smalluint)
  B := nil; V := TAMQPValue.UInt_(200); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 2) and (B[0] = $52) and (B[1] = $C8), 'UInt 200 small');

  // 8. UInt 70000 → $70 + 4 bytes
  B := nil; V := TAMQPValue.UInt_(70000); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 5) and (B[0] = $70) and (B[4] = $70), 'UInt 70000 full');

  // 9. ULong 0 → $44
  B := nil; V := TAMQPValue.ULong_(0); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 1) and (B[0] = $44), 'ULong 0 compact');

  // 10. ULong 16 → $53 $10 (smallulong)
  B := nil; V := TAMQPValue.ULong_(16); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 2) and (B[0] = $53) and (B[1] = $10), 'ULong 16 small');

  // 11. String "hi" → $A1 $02 $68 $69
  B := nil; V := TAMQPValue.Str_('hi'); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 4) and (B[0] = $A1) and (B[1] = 2) and (B[2] = $68) and (B[3] = $69), 'String "hi"');

  // 12. Symbol "AMQP" → $A3 $04 + ASCII
  B := nil; V := TAMQPValue.Sym_('AMQP'); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 6) and (B[0] = $A3) and (B[1] = 4), 'Symbol AMQP');

  // 13. Binary [1,2,3] → $A0 $03 $01 $02 $03
  B := nil; V := TAMQPValue.Bin_([1,2,3]); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 5) and (B[0] = $A0) and (B[1] = 3), 'Binary [1,2,3]');

  // 14. Int -1 → $54 $FF (small int)
  B := nil; V := TAMQPValue.Int_(-1); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 2) and (B[0] = $54) and (B[1] = $FF), 'Int -1 small');

  // 15. Long 300 → $81 + 8 bytes (too big for small long)
  B := nil; V := TAMQPValue.Long_(300); AMQPEncode(B, V); V.Free;
  Check((Length(B) = 9) and (B[0] = $81), 'Long 300 full');

  // 16. Decode roundtrip: UInt 70000
  B := nil; V := TAMQPValue.UInt_(70000); AMQPEncode(B, V); V.Free;
  O := 0; V := AMQPDecode(B, O); V.Free;
  Check((V.Kind = akUInt) and (V.UIntVal = 70000), 'Roundtrip UInt 70000');

  // Recreate since V was freed
  B := nil; var V2 := TAMQPValue.UInt_(70000); AMQPEncode(B, V2); V2.Free;
  O := 0; var V3 := AMQPDecode(B, O);
  Check((V3.Kind = akUInt) and (V3.UIntVal = 70000), 'Roundtrip UInt 70000 values');
  V3.Free;

  // 17. Decode roundtrip: String
  B := nil; var Vs := TAMQPValue.Str_('hello world'); AMQPEncode(B, Vs); Vs.Free;
  O := 0; var Vd := AMQPDecode(B, O);
  Check((Vd.Kind = akString) and (Vd.StrVal = 'hello world'), 'Roundtrip string');
  Vd.Free;

  // 18. Decode roundtrip: List [null, bool-true, uint-42]
  B := nil;
  var VL := TAMQPValue.NewList;
  VL.Items.Add(TAMQPValue.Null_);
  VL.Items.Add(TAMQPValue.Bool_(True));
  VL.Items.Add(TAMQPValue.UInt_(42));
  AMQPEncode(B, VL); VL.Free;
  O := 0; var VLD := AMQPDecode(B, O);
  Check((VLD.Kind = akList) and (VLD.Items.Count = 3), 'Roundtrip list 3 items');
  Check(VLD.Items[0].Kind = akNull, 'List[0] null');
  Check(VLD.Items[1].BoolVal = True, 'List[1] bool true');
  Check(VLD.Items[2].UIntVal = 42,   'List[2] uint 42');
  VLD.Free;

  // 19. Decode roundtrip: Map {sym→str}
  B := nil;
  var VM := TAMQPValue.NewMap;
  VM.Keys.Add(TAMQPValue.Sym_('key'));
  VM.Vals.Add(TAMQPValue.Str_('value'));
  AMQPEncode(B, VM); VM.Free;
  O := 0; var VMD := AMQPDecode(B, O);
  Check((VMD.Kind = akMap) and (VMD.Keys.Count = 1), 'Roundtrip map');
  Check(VMD.Keys[0].SymVal = 'key',    'Map key');
  Check(VMD.Vals[0].StrVal = 'value',  'Map value');
  VMD.Free;

  // 20. Decode roundtrip: Described
  B := nil;
  var VDesc := TAMQPValue.Create(akDescribed);
  VDesc.Descriptor := TAMQPValue.ULong_(42);
  VDesc.Payload    := TAMQPValue.Str_('test');
  AMQPEncode(B, VDesc); VDesc.Free;
  O := 0; var VDescD := AMQPDecode(B, O);
  Check((VDescD.Kind = akDescribed) and (VDescD.Descriptor.ULongVal = 42), 'Described roundtrip');
  Check(VDescD.Payload.StrVal = 'test', 'Described payload');
  VDescD.Free;
end;

// ── TestFrameCodec ─────────────────────────────────────────────────────────

procedure TestFrameCodec;
var B: TBytes; F: TAMQPFrame; O: Integer;
begin
  WriteLn('TestFrameCodec');

  // 1. AMQP protocol header
  B := AMQPProtoHeader(False);
  Check((Length(B) = 8) and (B[0] = Ord('A')) and (B[4] = 0) and (B[5] = 1), 'AMQP header bytes');

  // 2. SASL protocol header
  B := AMQPProtoHeader(True);
  Check((B[4] = 3) and (B[5] = 1), 'SASL header protocol-id=3');

  // 3. IsAMQPProtoHeader AMQP
  Check(IsAMQPProtoHeader(AMQPProtoHeader(False), False), 'IsAMQP header true');

  // 4. IsAMQPProtoHeader SASL
  Check(IsAMQPProtoHeader(AMQPProtoHeader(True), True), 'IsSASL header true');

  // 5. IsAMQP wrong protocol-id returns false
  Check(not IsAMQPProtoHeader(AMQPProtoHeader(True), False), 'SASL is not AMQP header');

  // 6. EncodeAMQPFrame size = 8 + payload
  var LPay: TBytes := [1,2,3];
  B := EncodeAMQPFrame(0, LPay);
  Check(Length(B) = 11, 'Frame size = 8+3');

  // 7. EncodeAMQPFrame header fields
  B := EncodeAMQPFrame($0042, LPay);
  var LSize: Cardinal := (Cardinal(B[0]) shl 24) or (Cardinal(B[1]) shl 16) or
                         (Cardinal(B[2]) shl 8) or B[3];
  Check(LSize = 11, 'Frame size field');
  Check(B[4] = 2, 'DOFF = 2');
  Check(B[5] = AMQP_FRAME_AMQP, 'TYPE = AMQP');
  Check((B[6] = 0) and (B[7] = $42), 'CHANNEL = $42');

  // 8. DecodeFrame roundtrip
  B := EncodeAMQPFrame($0007, [10, 20, 30]);
  O := 0; F := DecodeFrame(B, O);
  Check(F.Channel = 7, 'Decode channel = 7');
  Check(F.FrameType = AMQP_FRAME_AMQP, 'Decode type = AMQP');
  Check((Length(F.Payload) = 3) and (F.Payload[1] = 20), 'Decode payload');

  // 9. Heartbeat = 8 bytes, empty payload
  B := EncodeHeartbeat;
  O := 0; F := DecodeFrame(B, O);
  Check(Length(B) = 8, 'Heartbeat = 8 bytes');
  Check(Length(F.Payload) = 0, 'Heartbeat empty payload');

  // 10. SASL frame type
  B := EncodeSASLFrame([1,2]);
  O := 0; F := DecodeFrame(B, O);
  Check(F.FrameType = AMQP_FRAME_SASL, 'SASL frame type');
end;

// ── TestPerformatives ──────────────────────────────────────────────────────

procedure TestPerformatives;
var
  B:    TBytes;
  LO:   TAMQPOpen;
  LB:   TAMQPBegin;
  LA:   TAMQPAttach;
  LT:   TAMQPTransfer;
  LD:   TAMQPDisposition;
  LDet: TAMQPDetach;
  LF:   TAMQPFlow;
begin
  WriteLn('TestPerformatives');

  // 1. EncodeOpen → perfcode $10
  LO.ContainerID   := 'test-container';
  LO.Hostname      := 'localhost';
  LO.MaxFrameSize  := 65536;
  LO.ChannelMax    := 255;
  LO.IdleTimeoutMs := 30000;
  B := EncodeOpen(LO);
  Check(GetPerfCode(B) = $10, 'Open perf code $10');

  // 2. DecodeOpen roundtrip
  var LO2 := DecodeOpen(B);
  Check(LO2.ContainerID  = 'test-container', 'Open ContainerID roundtrip');
  Check(LO2.Hostname     = 'localhost',       'Open Hostname roundtrip');
  Check(LO2.MaxFrameSize = 65536,             'Open MaxFrameSize');
  Check(LO2.ChannelMax   = 255,               'Open ChannelMax');

  // 3. EncodeBegin → perfcode $11
  LB.RemoteChannel  := 0;
  LB.NextOutgoingID := 1;
  LB.IncomingWindow := $7FFFFFFF;
  LB.OutgoingWindow := $7FFFFFFF;
  LB.HandleMax      := 1023;
  B := EncodeBegin(LB);
  Check(GetPerfCode(B) = $11, 'Begin perf code $11');

  // 4. DecodeBegin roundtrip
  var LB2 := DecodeBegin(B);
  Check(LB2.IncomingWindow = Cardinal($7FFFFFFF), 'Begin IncomingWindow');
  Check(LB2.HandleMax      = 1023,                'Begin HandleMax');

  // 5. EncodeAttach sender → perfcode $12, role false
  LA.Name              := 'sender-0';
  LA.Handle            := 0;
  LA.Role              := AMQP_ROLE_SENDER;
  LA.SndSettle         := AMQP_SND_UNSETTLED;
  LA.RcvSettle         := AMQP_RCV_FIRST;
  LA.Source            := '';
  LA.Target            := 'test-queue';
  LA.InitDeliveryCount := 0;
  B := EncodeAttach(LA);
  Check(GetPerfCode(B) = $12, 'Attach perf code $12');

  // 6. DecodeAttach roundtrip
  var LA2 := DecodeAttach(B);
  Check(LA2.Name   = 'sender-0',  'Attach name');
  Check(LA2.Handle = 0,           'Attach handle');
  Check(LA2.Role   = False,       'Attach role=sender');
  Check(LA2.Target = 'test-queue','Attach target');

  // 7. EncodeTransfer → perfcode $14
  LT.Handle      := 0;
  LT.DeliveryID  := 42;
  LT.DeliveryTag := [0,0,0,42];
  LT.Settled     := True;
  LT.More        := False;
  B := EncodeTransfer(LT);
  Check(GetPerfCode(B) = $14, 'Transfer perf code $14');

  // 8. DecodeTransfer roundtrip
  var LT2 := DecodeTransfer(B);
  Check(LT2.Handle     = 0,  'Transfer handle');
  Check(LT2.DeliveryID = 42, 'Transfer delivery-id');
  Check(LT2.Settled    = True, 'Transfer settled');

  // 9. EncodeDisposition → perfcode $15
  LD.Role    := AMQP_ROLE_RECEIVER;
  LD.First   := 5;
  LD.Last    := 5;
  LD.Settled := True;
  B := EncodeDisposition(LD);
  Check(GetPerfCode(B) = $15, 'Disposition perf code $15');

  // 10. DecodeDisposition roundtrip
  var LD2 := DecodeDisposition(B);
  Check(LD2.First   = 5,   'Disposition first');
  Check(LD2.Settled = True, 'Disposition settled');

  // 11. EncodeDetach → perfcode $16
  LDet.Handle := 0;
  LDet.Closed := True;
  B := EncodeDetach(LDet);
  Check(GetPerfCode(B) = $16, 'Detach perf code $16');

  // 12. DecodeDetach roundtrip
  var LDet2 := DecodeDetach(B);
  Check(LDet2.Handle = 0,   'Detach handle');
  Check(LDet2.Closed = True,'Detach closed');

  // 13. EncodeEnd → perfcode $17
  B := EncodeEnd;
  Check(GetPerfCode(B) = $17, 'End perf code $17');

  // 14. EncodeClose → perfcode $18
  B := EncodeClose;
  Check(GetPerfCode(B) = $18, 'Close perf code $18');

  // 15. EncodeFlow → perfcode $13
  LF.NextIncomingID := 0;
  LF.IncomingWindow := $7FFFFFFF;
  LF.NextOutgoingID := 0;
  LF.OutgoingWindow := 0;
  LF.Handle         := 1;
  LF.DeliveryCount  := 0;
  LF.LinkCredit     := 100;
  B := EncodeFlow(LF);
  Check(GetPerfCode(B) = $13, 'Flow perf code $13');

  // 16. DecodeFlow roundtrip
  var LF2 := DecodeFlow(B);
  Check(LF2.Handle     = 1,   'Flow handle');
  Check(LF2.LinkCredit = 100, 'Flow link-credit');

  // 17. EncodeAttach receiver
  LA.Name   := 'receiver-1';
  LA.Handle := 1;
  LA.Role   := AMQP_ROLE_RECEIVER;
  LA.Source := 'my-source';
  LA.Target := '';
  B := EncodeAttach(LA);
  var LA3 := DecodeAttach(B);
  Check(LA3.Role   = True,       'Attach role=receiver');
  Check(LA3.Source = 'my-source','Attach source roundtrip');

  // 18. EncodeDataSection starts with $00
  B := EncodeDataSection(TEncoding.UTF8.GetBytes('test'));
  Check((Length(B) > 4) and (B[0] = $00), 'DataSection starts with $00');

  // 19. DataSection descriptor code = $75
  Check(GetPerfCode(B) = $75, 'DataSection code $75');

  // 20. DecodeDataSection
  B := EncodeDataSection(TEncoding.UTF8.GetBytes('hello'));
  var LData := DecodeDataSection(B);
  Check(TEncoding.UTF8.GetString(LData) = 'hello', 'Decode data section');

  // 21. GetPerfSize
  B := EncodeOpen(LO);
  var LSz := GetPerfSize(B);
  Check((LSz > 0) and (LSz <= Length(B)), 'GetPerfSize in range');
end;

// ── TestSASL ────────────────────────────────────────────────────────────────

procedure TestSASL;
var B: TBytes;
begin
  WriteLn('TestSASL');

  // 1. EncodeSaslInit perfcode $41
  B := EncodeSaslInit('ANONYMOUS', nil);
  Check(GetPerfCode(B) = $41, 'SaslInit code $41');

  // 2. EncodeSaslMechanisms perfcode $40
  B := EncodeSaslMechanisms(['ANONYMOUS', 'PLAIN']);
  Check(GetPerfCode(B) = $40, 'SaslMechanisms code $40');

  // 3. DecodeSaslMechanisms
  var LMechs := DecodeSaslMechanisms(B);
  Check(Length(LMechs) = 2,            'SaslMechanisms count=2');
  Check(LMechs[0] = 'ANONYMOUS',       'SaslMechanisms[0]');
  Check(LMechs[1] = 'PLAIN',           'SaslMechanisms[1]');

  // 4. EncodeSaslOutcome perfcode $44
  B := EncodeSaslOutcome(0);
  Check(GetPerfCode(B) = $44, 'SaslOutcome code $44');

  // 5. DecodeSaslOutcome code=0
  Check(DecodeSaslOutcome(B) = 0, 'SaslOutcome code=0 success');

  // 6. SaslInit PLAIN encodes mechanism correctly
  var LInit := TEncoding.UTF8.GetBytes(#0 + 'user' + #0 + 'pass');
  B := EncodeSaslInit('PLAIN', LInit);
  var O := 0;
  var LV := AMQPDecode(B, O);
  Check(ListStr(LV, 0) = 'PLAIN', 'SaslInit mechanism=PLAIN');
  LV.Free;
end;

// ── TestFunctional ──────────────────────────────────────────────────────────

procedure TestFunctional;
const
  BASE_PORT = 15680;
var
  LServer: TMockServer;
  LClient: TAMQPClient;
  LPort:   Integer;
begin
  WriteLn('TestFunctional');

  // Test 1: Connect + Open + Close (no SASL)
  LPort  := BASE_PORT;
  LServer := TMockServer.Create(LPort);
  LClient := TAMQPClient.Create;
  try
    LClient.Connect('127.0.0.1', LPort);
    LClient.Open('test-container');
    Check(LClient.LastOpen.ContainerID = 'mock-server', 'Connect+Open: server container-id');
    LClient.Begin_;
    Check(LClient.LastBegin.IncomingWindow = Cardinal($7FFFFFFF), 'Begin: incoming-window');
    LClient.End_;
    LClient.Close;
    LClient.Disconnect;
    Check(True, 'Connect/Open/Begin/End/Close no error');
  except on E: Exception do
    Check(False, 'Connect exception: ' + E.Message);
  end;
  LClient.Free;
  LServer.Free;

  // Test 2: Attach sender
  LPort   := BASE_PORT + 1;
  LServer := TMockServer.Create(LPort);
  LClient := TAMQPClient.Create;
  try
    LClient.Connect('127.0.0.1', LPort);
    LClient.Open('c2');
    LClient.Begin_;
    var LOK := LClient.AttachSender('test-queue', 0);
    Check(LOK, 'AttachSender returns true');
    Check(LClient.LastOpen.MaxFrameSize = 65536, 'Server MaxFrameSize=65536');
    LClient.Detach(0);
    LClient.End_;
    LClient.Close;
    LClient.Disconnect;
  except on E: Exception do
    Check(False, 'AttachSender exception: ' + E.Message);
  end;
  LClient.Free;
  LServer.Free;

  // Test 3: Send message (settled) → server counts it
  LPort   := BASE_PORT + 2;
  LServer := TMockServer.Create(LPort);
  LClient := TAMQPClient.Create;
  try
    LClient.Connect('127.0.0.1', LPort);
    LClient.Open('c3');
    LClient.Begin_;
    LClient.AttachSender('q1', 0);
    var LData := TEncoding.UTF8.GetBytes('hello AMQP');
    var LSent := LClient.Send(0, LData, True);
    Check(LSent, 'Send returns true');
    Sleep(100); // allow server to process
    Check(LServer.MsgCount = 1, 'Server received 1 message');
    LClient.Detach(0);
    LClient.End_;
    LClient.Close;
    LClient.Disconnect;
  except on E: Exception do
    Check(False, 'Send exception: ' + E.Message);
  end;
  LClient.Free;
  LServer.Free;

  // Test 4: Send unsettled → receive Disposition
  LPort   := BASE_PORT + 3;
  LServer := TMockServer.Create(LPort);
  LClient := TAMQPClient.Create;
  try
    LClient.Connect('127.0.0.1', LPort);
    LClient.Open('c4');
    LClient.Begin_;
    LClient.AttachSender('q2', 0);
    var LData2 := TEncoding.UTF8.GetBytes('unsettled');
    var LSent2 := LClient.Send(0, LData2, False);  // unsettled, waits for Disposition
    Check(LSent2, 'Unsettled send: Disposition received');
    LClient.Detach(0);
    LClient.End_;
    LClient.Close;
    LClient.Disconnect;
  except on E: Exception do
    Check(False, 'Unsettled send exception: ' + E.Message);
  end;
  LClient.Free;
  LServer.Free;

  // Test 5: AttachReceiver + receive message from server
  LPort   := BASE_PORT + 4;
  LServer := TMockServer.Create(LPort, True {echo mode});
  LClient := TAMQPClient.Create;
  var LMsgReceived := 0;
  var LMsgData: TBytes;
  LClient.OnMessage := procedure(AHandle: Cardinal; const APayload: TBytes)
    begin
      Inc(LMsgReceived);
      LMsgData := DecodeDataSection(APayload);
    end;
  try
    LClient.Connect('127.0.0.1', LPort);
    LClient.Open('c5');
    LClient.Begin_;
    LClient.AttachReceiver('source-q', 1, 1);
    Sleep(300); // allow server to send Transfer
    Check(LMsgReceived = 1, 'Received 1 message from server');
    Check(TEncoding.UTF8.GetString(LMsgData) = 'hello from server', 'Message payload correct');
    LClient.Detach(1);
    LClient.End_;
    LClient.Close;
    LClient.Disconnect;
  except on E: Exception do
    Check(False, 'Receive exception: ' + E.Message);
  end;
  LClient.Free;
  LServer.Free;

  // Test 6: Multiple messages
  LPort   := BASE_PORT + 5;
  LServer := TMockServer.Create(LPort);
  LClient := TAMQPClient.Create;
  try
    LClient.Connect('127.0.0.1', LPort);
    LClient.Open('c6');
    LClient.Begin_;
    LClient.AttachSender('q3', 0);
    var LData3 := TEncoding.UTF8.GetBytes('msg');
    LClient.Send(0, LData3, True);
    LClient.Send(0, LData3, True);
    LClient.Send(0, LData3, True);
    Sleep(200);
    Check(LServer.MsgCount = 3, 'Server received 3 messages');
    LClient.Detach(0);
    LClient.End_;
    LClient.Close;
    LClient.Disconnect;
  except on E: Exception do
    Check(False, 'Multiple send exception: ' + E.Message);
  end;
  LClient.Free;
  LServer.Free;
end;

// ── Main ────────────────────────────────────────────────────────────────────

begin
  try
    TestTypeCodec;
    TestFrameCodec;
    TestPerformatives;
    TestSASL;
    TestFunctional;

    WriteLn;
    WriteLn('Results: ', GPass, '/', GPass + GFail, ' passed');
    if GFail = 0 then WriteLn('ALL PASS')
    else WriteLn('FAILURES: ', GFail);
  except
    on E: Exception do WriteLn('FATAL: ', E.Message);
  end;
  Flush(Output);
end.
