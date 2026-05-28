unit mDNS.Types;

(*
  mDNS (RFC 6762) + DNS-SD (RFC 6763) codec.
  DNS wire format: header, questions, resource records (A, PTR, SRV, TXT).
  Name encoding: flat labels on write; compression-aware on read.
*)

interface

uses
  System.SysUtils, System.Classes;

const
  MDNS_ADDR = '224.0.0.251';
  MDNS_PORT = 5353;

  DNS_TYPE_A   = 1;
  DNS_TYPE_PTR = 12;
  DNS_TYPE_TXT = 16;
  DNS_TYPE_SRV = 33;
  DNS_TYPE_ANY = 255;

  DNS_CLASS_IN    = $0001;
  DNS_CACHE_FLUSH = $8000;   // mDNS cache-flush bit ORed with class

  DNS_FLAG_QR = $8000;       // Query(0) / Response(1)
  DNS_FLAG_AA = $0400;       // Authoritative Answer

type
  TDNSQuestion = record
    Name:   string;
    QType:  Word;
    QClass: Word;
  end;

  TDNSRecord = record
    Name:   string;
    RType:  Word;
    RClass: Word;
    TTL:    Cardinal;
    // A
    IPv4:     string;
    // PTR
    PtrName:  string;
    // TXT
    TXTEntries: TArray<string>;
    // SRV
    Priority, Weight, Port: Word;
    Target: string;
  end;

  TDNSMessage = record
    ID:         Word;
    Flags:      Word;
    Questions:  TArray<TDNSQuestion>;
    Answers:    TArray<TDNSRecord>;
    Additional: TArray<TDNSRecord>;
  end;

  TServiceInfo = record
    InstanceName: string;   // "My Printer"
    ServiceType:  string;   // "_ipp._tcp"  (no domain)
    Domain:       string;   // "local"
    HostName:     string;   // "myprinter.local"
    Port:         Word;
    TXTEntries:   TArray<string>;
    IPv4:         string;
  end;

// ── Name codec ────────────────────────────────────────────────────────────────

procedure AppendDNSName(var B: TBytes; const AName: string);
function  ReadDNSName(const B: TBytes; var O: Integer): string;

// ── Message codec ─────────────────────────────────────────────────────────────

function EncodeDNSMessage(const AMsg: TDNSMessage): TBytes;
function DecodeDNSMessage(const B: TBytes): TDNSMessage;

// ── DNS-SD convenience ────────────────────────────────────────────────────────

function BuildBrowseQuery(const AServiceType: string): TBytes;
function BuildAnnounce(const AService: TServiceInfo; ATTL: Cardinal = 4500): TBytes;
function ParseServiceFromMsg(const AMsg: TDNSMessage): TArray<TServiceInfo>;

implementation

// ── Byte helpers ──────────────────────────────────────────────────────────────

procedure AppendByte(var B: TBytes; V: Byte);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 1); B[N] := V;
end;

procedure AppendBytes(var B: TBytes; const V: TBytes);
var N: Integer;
begin
  N := Length(B);
  if Length(V) = 0 then Exit;
  SetLength(B, N + Length(V));
  Move(V[0], B[N], Length(V));
end;

procedure AppendU16(var B: TBytes; V: Word);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 2);
  B[N] := (V shr 8) and $FF; B[N+1] := V and $FF;
end;

procedure AppendU32(var B: TBytes; V: Cardinal);
var N: Integer;
begin
  N := Length(B); SetLength(B, N + 4);
  B[N]   := (V shr 24) and $FF; B[N+1] := (V shr 16) and $FF;
  B[N+2] := (V shr 8)  and $FF; B[N+3] := V and $FF;
end;

function ReadU16(const B: TBytes; O: Integer): Word;
begin
  Result := (Word(B[O]) shl 8) or B[O+1];
end;

function ReadU32(const B: TBytes; O: Integer): Cardinal;
begin
  Result := (Cardinal(B[O]) shl 24) or (Cardinal(B[O+1]) shl 16)
          or (Cardinal(B[O+2]) shl 8) or B[O+3];
end;

// ── DNS name ──────────────────────────────────────────────────────────────────

procedure AppendDNSName(var B: TBytes; const AName: string);
var
  LParts: TArray<string>;
  LLabel: TBytes;
  I, N: Integer;
begin
  if AName = '' then begin AppendByte(B, 0); Exit; end;
  LParts := AName.Split(['.']);
  for I := 0 to High(LParts) do begin
    LLabel := TEncoding.UTF8.GetBytes(LParts[I]);
    N := Length(B);
    SetLength(B, N + 1 + Length(LLabel));
    B[N] := Byte(Length(LLabel));
    if Length(LLabel) > 0 then Move(LLabel[0], B[N+1], Length(LLabel));
  end;
  AppendByte(B, 0);
end;

function ReadDNSName(const B: TBytes; var O: Integer): string;
var
  LResult: string;
  LLabel: TBytes;
  LLen: Byte;
  LPtr: Integer;
  LJumped: Boolean;
begin
  LResult := ''; LJumped := False; LPtr := O;
  while LPtr < Length(B) do begin
    LLen := B[LPtr];
    if LLen = 0 then begin
      if not LJumped then O := LPtr + 1;
      Break;
    end;
    if (LLen and $C0) = $C0 then begin
      if not LJumped then O := LPtr + 2;
      LJumped := True;
      LPtr    := ((LLen and $3F) shl 8) or B[LPtr + 1];
      Continue;
    end;
    Inc(LPtr);
    SetLength(LLabel, LLen);
    Move(B[LPtr], LLabel[0], LLen);
    Inc(LPtr, LLen);
    if LResult <> '' then LResult := LResult + '.';
    LResult := LResult + TEncoding.UTF8.GetString(LLabel);
  end;
  Result := LResult;
end;

// ── RDATA encode ──────────────────────────────────────────────────────────────

function EncodeRData(const ARec: TDNSRecord): TBytes;
var
  LEntry: TBytes;
  LParts: TArray<string>;
  I, N: Integer;
begin
  Result := nil;
  case ARec.RType of
    DNS_TYPE_A: begin
      SetLength(Result, 4);
      LParts := ARec.IPv4.Split(['.']);
      for I := 0 to 3 do
        Result[I] := StrToIntDef(LParts[I], 0);
    end;
    DNS_TYPE_PTR:
      AppendDNSName(Result, ARec.PtrName);
    DNS_TYPE_TXT: begin
      for var S in ARec.TXTEntries do begin
        LEntry := TEncoding.UTF8.GetBytes(S);
        AppendByte(Result, Byte(Length(LEntry)));
        AppendBytes(Result, LEntry);
      end;
      if Length(ARec.TXTEntries) = 0 then AppendByte(Result, 0);
    end;
    DNS_TYPE_SRV: begin
      AppendU16(Result, ARec.Priority);
      AppendU16(Result, ARec.Weight);
      AppendU16(Result, ARec.Port);
      AppendDNSName(Result, ARec.Target);
    end;
  end;
end;

// ── RR encode / decode ────────────────────────────────────────────────────────

procedure AppendRecord(var B: TBytes; const ARec: TDNSRecord);
var LRD: TBytes; N: Integer;
begin
  AppendDNSName(B, ARec.Name);
  AppendU16(B, ARec.RType);
  AppendU16(B, ARec.RClass);
  AppendU32(B, ARec.TTL);
  LRD := EncodeRData(ARec);
  AppendU16(B, Word(Length(LRD)));
  N := Length(B);
  SetLength(B, N + Length(LRD));
  if Length(LRD) > 0 then Move(LRD[0], B[N], Length(LRD));
end;

function ReadRecord(const B: TBytes; var O: Integer): TDNSRecord;
var
  LRDLen, LEnd, LO: Integer;
  LEntry: TBytes;
  LLen: Integer;
begin
  Result := Default(TDNSRecord);
  Result.Name   := ReadDNSName(B, O);
  Result.RType  := ReadU16(B, O); Inc(O, 2);
  Result.RClass := ReadU16(B, O); Inc(O, 2);
  Result.TTL    := ReadU32(B, O); Inc(O, 4);
  LRDLen        := ReadU16(B, O); Inc(O, 2);
  LEnd := O + LRDLen;
  LO   := O;
  case Result.RType of
    DNS_TYPE_A:
      Result.IPv4 := Format('%d.%d.%d.%d', [B[LO], B[LO+1], B[LO+2], B[LO+3]]);
    DNS_TYPE_PTR:
      Result.PtrName := ReadDNSName(B, LO);
    DNS_TYPE_TXT:
      while LO < LEnd do begin
        LLen := B[LO]; Inc(LO);
        if (LLen > 0) and (LO + LLen <= LEnd) then begin
          SetLength(LEntry, LLen);
          Move(B[LO], LEntry[0], LLen);
          Inc(LO, LLen);
          Result.TXTEntries := Result.TXTEntries + [TEncoding.UTF8.GetString(LEntry)];
        end;
      end;
    DNS_TYPE_SRV: begin
      Result.Priority := ReadU16(B, LO); Inc(LO, 2);
      Result.Weight   := ReadU16(B, LO); Inc(LO, 2);
      Result.Port     := ReadU16(B, LO); Inc(LO, 2);
      Result.Target   := ReadDNSName(B, LO);
    end;
  end;
  O := LEnd;
end;

// ── Message encode / decode ───────────────────────────────────────────────────

function EncodeDNSMessage(const AMsg: TDNSMessage): TBytes;
var I: Integer;
begin
  Result := nil;
  AppendU16(Result, AMsg.ID);
  AppendU16(Result, AMsg.Flags);
  AppendU16(Result, Word(Length(AMsg.Questions)));
  AppendU16(Result, Word(Length(AMsg.Answers)));
  AppendU16(Result, 0);  // NSCOUNT
  AppendU16(Result, Word(Length(AMsg.Additional)));
  for I := 0 to High(AMsg.Questions) do begin
    AppendDNSName(Result, AMsg.Questions[I].Name);
    AppendU16(Result, AMsg.Questions[I].QType);
    AppendU16(Result, AMsg.Questions[I].QClass);
  end;
  for I := 0 to High(AMsg.Answers)    do AppendRecord(Result, AMsg.Answers[I]);
  for I := 0 to High(AMsg.Additional) do AppendRecord(Result, AMsg.Additional[I]);
end;

function DecodeDNSMessage(const B: TBytes): TDNSMessage;
var
  O, QDCOUNT, ANCOUNT, NSCOUNT, ARCOUNT, I: Integer;
begin
  Result := Default(TDNSMessage);
  O := 0;
  Result.ID    := ReadU16(B, O); Inc(O, 2);
  Result.Flags := ReadU16(B, O); Inc(O, 2);
  QDCOUNT      := ReadU16(B, O); Inc(O, 2);
  ANCOUNT      := ReadU16(B, O); Inc(O, 2);
  NSCOUNT      := ReadU16(B, O); Inc(O, 2);
  ARCOUNT      := ReadU16(B, O); Inc(O, 2);
  SetLength(Result.Questions, QDCOUNT);
  for I := 0 to QDCOUNT - 1 do begin
    Result.Questions[I].Name   := ReadDNSName(B, O);
    Result.Questions[I].QType  := ReadU16(B, O); Inc(O, 2);
    Result.Questions[I].QClass := ReadU16(B, O); Inc(O, 2);
  end;
  SetLength(Result.Answers, ANCOUNT);
  for I := 0 to ANCOUNT - 1 do Result.Answers[I] := ReadRecord(B, O);
  for I := 0 to NSCOUNT - 1 do ReadRecord(B, O);   // authority — discard
  SetLength(Result.Additional, ARCOUNT);
  for I := 0 to ARCOUNT - 1 do Result.Additional[I] := ReadRecord(B, O);
end;

// ── DNS-SD ────────────────────────────────────────────────────────────────────

function BuildBrowseQuery(const AServiceType: string): TBytes;
var LMsg: TDNSMessage; LQ: TDNSQuestion;
begin
  LMsg := Default(TDNSMessage);
  LMsg.Flags := 0;  // standard query
  LQ.Name   := AServiceType + '.local';
  LQ.QType  := DNS_TYPE_PTR;
  LQ.QClass := DNS_CLASS_IN;
  LMsg.Questions := [LQ];
  Result := EncodeDNSMessage(LMsg);
end;

function BuildAnnounce(const AService: TServiceInfo; ATTL: Cardinal): TBytes;
var
  LMsg:       TDNSMessage;
  LFullName:  string;    // "My Printer._ipp._tcp.local"
  LSvcFull:   string;    // "_ipp._tcp.local"
  LPtr, LSrv, LTxt, LA: TDNSRecord;
begin
  LFullName := AService.InstanceName + '.' + AService.ServiceType + '.' + AService.Domain;
  LSvcFull  := AService.ServiceType + '.' + AService.Domain;

  LMsg := Default(TDNSMessage);
  LMsg.Flags := DNS_FLAG_QR or DNS_FLAG_AA;

  LPtr         := Default(TDNSRecord);
  LPtr.Name    := LSvcFull;
  LPtr.RType   := DNS_TYPE_PTR;
  LPtr.RClass  := DNS_CLASS_IN;
  LPtr.TTL     := ATTL;
  LPtr.PtrName := LFullName;

  LSrv          := Default(TDNSRecord);
  LSrv.Name     := LFullName;
  LSrv.RType    := DNS_TYPE_SRV;
  LSrv.RClass   := DNS_CLASS_IN or DNS_CACHE_FLUSH;
  LSrv.TTL      := ATTL;
  LSrv.Priority := 0;
  LSrv.Weight   := 0;
  LSrv.Port     := AService.Port;
  LSrv.Target   := AService.HostName;

  LTxt            := Default(TDNSRecord);
  LTxt.Name       := LFullName;
  LTxt.RType      := DNS_TYPE_TXT;
  LTxt.RClass     := DNS_CLASS_IN or DNS_CACHE_FLUSH;
  LTxt.TTL        := ATTL;
  LTxt.TXTEntries := AService.TXTEntries;

  LMsg.Answers := [LPtr, LSrv, LTxt];

  if AService.IPv4 <> '' then begin
    LA        := Default(TDNSRecord);
    LA.Name   := AService.HostName;
    LA.RType  := DNS_TYPE_A;
    LA.RClass := DNS_CLASS_IN or DNS_CACHE_FLUSH;
    LA.TTL    := ATTL;
    LA.IPv4   := AService.IPv4;
    LMsg.Additional := [LA];
  end;

  Result := EncodeDNSMessage(LMsg);
end;

function ParseServiceFromMsg(const AMsg: TDNSMessage): TArray<TServiceInfo>;
var
  I, J:     Integer;
  LSvc:     TServiceInfo;
  LFull:    string;
  LDotPos:  Integer;
begin
  Result := nil;
  for I := 0 to High(AMsg.Answers) do begin
    if AMsg.Answers[I].RType <> DNS_TYPE_PTR then Continue;

    LSvc := Default(TServiceInfo);
    LFull := AMsg.Answers[I].PtrName;

    // Extract domain (last label of PTR.Name, e.g. "local")
    var LPTRName := AMsg.Answers[I].Name;
    var LLastDot := LPTRName.LastIndexOf('.');
    if LLastDot >= 0 then begin
      LSvc.Domain      := LPTRName.Substring(LLastDot + 1);
      LSvc.ServiceType := LPTRName.Substring(0, LLastDot);
    end else begin
      LSvc.Domain      := LPTRName;
      LSvc.ServiceType := '';
    end;

    // Instance name = PtrName minus "." + PTRName at end
    var LSuffix := '.' + LPTRName;
    if LFull.EndsWith(LSuffix) then
      LSvc.InstanceName := LFull.Substring(0, LFull.Length - LSuffix.Length)
    else
      LSvc.InstanceName := LFull;

    // Find SRV in answers or additional
    for J := 0 to High(AMsg.Answers) do
      if (AMsg.Answers[J].RType = DNS_TYPE_SRV) and (AMsg.Answers[J].Name = LFull) then begin
        LSvc.Port     := AMsg.Answers[J].Port;
        LSvc.HostName := AMsg.Answers[J].Target;
        Break;
      end;
    for J := 0 to High(AMsg.Additional) do
      if (AMsg.Additional[J].RType = DNS_TYPE_SRV) and (AMsg.Additional[J].Name = LFull) then begin
        LSvc.Port     := AMsg.Additional[J].Port;
        LSvc.HostName := AMsg.Additional[J].Target;
        Break;
      end;

    // Find TXT in answers
    for J := 0 to High(AMsg.Answers) do
      if (AMsg.Answers[J].RType = DNS_TYPE_TXT) and (AMsg.Answers[J].Name = LFull) then begin
        LSvc.TXTEntries := AMsg.Answers[J].TXTEntries;
        Break;
      end;

    // Find A in additional
    for J := 0 to High(AMsg.Additional) do
      if (AMsg.Additional[J].RType = DNS_TYPE_A) and (AMsg.Additional[J].Name = LSvc.HostName) then begin
        LSvc.IPv4 := AMsg.Additional[J].IPv4;
        Break;
      end;

    Result := Result + [LSvc];
  end;
end;

end.
