unit STOMP.Types;

(*
  STOMP 1.1/1.2 types and frame codec.

  Wire format of a STOMP frame:
    COMMAND\n
    header1:value1\n
    header2:value2\n
    \n
    [body bytes]
    \0

  TSTOMPFrame handles Encode (struct -> bytes) and TryDecode (bytes -> struct).
  Content-length is computed automatically on Encode when body is non-empty,
  and honoured on TryDecode to allow binary bodies containing NULL bytes.

  Header access:
    Frame.SetHeader('destination', '/queue/test');
    Frame.GetHeader('destination')   -> '/queue/test'
    Frame.HeaderExists('receipt')    -> True / False

  Encode example:
    F := TSTOMPFrame.Create('SEND');
    F.SetHeader('destination', '/topic/sensor');
    F.Body := TEncoding.UTF8.GetBytes('hello');
    Bytes := F.Encode;
    F.Free;

  TryDecode example (buffer-based, useful for testing):
    Off := 0;
    while TSTOMPFrame.TryDecode(Buffer, Off, Frame) do
    begin
      Writeln(Frame.Command);
      Frame.Free;
    end;
*)

interface

uses
  System.SysUtils,
  System.Classes;

type
  TSTOMPAckMode = (
    amAuto,             // ack:auto             — no explicit ACK required
    amClient,           // ack:client           — ACK all up to this message
    amClientIndividual  // ack:client-individual — ACK each message individually
  );

  ESTOMPError        = class(Exception);
  ESTOMPConnectError = class(ESTOMPError);
  ESTOMPTimeout      = class(ESTOMPError);

  TSTOMPFrame = class;

  TSTOMPMessageEvent = reference to procedure(
    const ADestination: string;
    const AMessageId:   string;
    const ABody:        TBytes;
    AFrame:             TSTOMPFrame);

  TSTOMPErrorEvent = reference to procedure(
    const AMessage: string;
    const ADetail:  string);

  TSTOMPFrame = class
  private
    FHeaders: TStringList;
  public
    Command: string;
    Body:    TBytes;

    constructor Create(const ACommand: string = '');
    destructor  Destroy; override;

    // Header access — key lookup is case-sensitive (per STOMP spec).
    function  GetHeader(const AKey: string): string;
    procedure SetHeader(const AKey, AValue: string);
    function  HeaderExists(const AKey: string): Boolean;
    property  Headers: TStringList read FHeaders;

    // Serialize to wire bytes.
    // content-length is computed and injected automatically when Body is non-empty.
    function Encode: TBytes;

    // Parse one frame from AData starting at AOffset.
    // Returns True and advances AOffset past the frame's NULL terminator.
    // Returns False (AOffset unchanged) if the buffer holds an incomplete frame.
    // Caller owns the returned frame.
    class function TryDecode(const AData: TBytes; var AOffset: Integer;
                              out AFrame: TSTOMPFrame): Boolean; static;
  end;

const
  AckModeStr: array[TSTOMPAckMode] of string = (
    'auto', 'client', 'client-individual');

implementation

{ TSTOMPFrame }

constructor TSTOMPFrame.Create(const ACommand: string);
begin
  inherited Create;
  Command  := ACommand;
  FHeaders := TStringList.Create;
  FHeaders.NameValueSeparator := ':';
end;

destructor TSTOMPFrame.Destroy;
begin
  FHeaders.Free;
  inherited;
end;

function TSTOMPFrame.GetHeader(const AKey: string): string;
begin
  Result := FHeaders.Values[AKey];
end;

procedure TSTOMPFrame.SetHeader(const AKey, AValue: string);
var
  LIdx: Integer;
begin
  LIdx := FHeaders.IndexOfName(AKey);
  if LIdx >= 0 then FHeaders.Delete(LIdx);
  FHeaders.Add(AKey + ':' + AValue);
end;

function TSTOMPFrame.HeaderExists(const AKey: string): Boolean;
begin
  Result := FHeaders.IndexOfName(AKey) >= 0;
end;

function TSTOMPFrame.Encode: TBytes;
var
  SB:   TStringBuilder;
  I:    Integer;
  LHdr: TBytes;
begin
  SB := TStringBuilder.Create;
  try
    SB.Append(Command).Append(#10);
    for I := 0 to FHeaders.Count - 1 do
    begin
      // Skip any manually-set content-length; we recalculate below.
      if SameText(FHeaders.Names[I], 'content-length') then Continue;
      SB.Append(FHeaders.Names[I]).Append(':')
        .Append(FHeaders.ValueFromIndex[I]).Append(#10);
    end;
    if Length(Body) > 0 then
      SB.Append('content-length:').Append(IntToStr(Length(Body))).Append(#10);
    SB.Append(#10);  // blank line separating headers from body

    LHdr := TEncoding.UTF8.GetBytes(SB.ToString);
    SetLength(Result, Length(LHdr) + Length(Body) + 1);  // +1 for NULL
    Move(LHdr[0], Result[0], Length(LHdr));
    if Length(Body) > 0 then
      Move(Body[0], Result[Length(LHdr)], Length(Body));
    Result[High(Result)] := 0;  // NULL terminator
  finally
    SB.Free;
  end;
end;

class function TSTOMPFrame.TryDecode(const AData: TBytes; var AOffset: Integer;
                                      out AFrame: TSTOMPFrame): Boolean;
var
  I:          Integer;
  LStart:     Integer;
  LNullPos:   Integer;
  LBodyStart: Integer;
  LHdrBytes:  TBytes;
  LHdrText:   string;
  LLines:     TArray<string>;
  LLine:      string;
  LCmd:       string;
  LColPos:    Integer;
  LKey:       string;
  LVal:       string;
  LContentLen: Integer;
  LBodyEnd:   Integer;
begin
  AFrame := nil;
  Result := False;

  // Skip leading heartbeat newlines
  I := AOffset;
  while (I < Length(AData)) and ((AData[I] = 10) or (AData[I] = 13)) do
    Inc(I);
  if I >= Length(AData) then Exit;

  // Locate NULL terminator (end of frame)
  LNullPos := -1;
  for var J := I to Length(AData) - 1 do
    if AData[J] = 0 then begin LNullPos := J; Break; end;
  if LNullPos < 0 then Exit;  // incomplete frame

  LStart := I;

  // Find blank line (header / body separator): first occurrence of \n\n or \r\n\r\n
  LBodyStart := LNullPos;  // fallback: no body
  I := LStart;
  while I < LNullPos do
  begin
    if (AData[I] = 10) and (I + 1 <= LNullPos) and (AData[I + 1] = 10) then
    begin
      LBodyStart := I + 2;
      Break;
    end;
    if (AData[I] = 13) and (I + 3 <= LNullPos) and
       (AData[I+1] = 10) and (AData[I+2] = 13) and (AData[I+3] = 10) then
    begin
      LBodyStart := I + 4;
      Break;
    end;
    Inc(I);
  end;

  // Parse header section as UTF-8 text
  SetLength(LHdrBytes, LBodyStart - LStart);
  Move(AData[LStart], LHdrBytes[0], LBodyStart - LStart);
  LHdrText := TEncoding.UTF8.GetString(LHdrBytes);

  LLines := LHdrText.Split([#10]);
  if Length(LLines) = 0 then Exit;

  LCmd := LLines[0].Trim([#13, #10, ' ']);
  if LCmd = '' then Exit;

  AFrame := TSTOMPFrame.Create(LCmd);
  LContentLen := -1;

  for var LineIdx := 1 to High(LLines) do
  begin
    LLine := LLines[LineIdx].Trim([#13, #10]);
    if LLine = '' then Break;
    LColPos := Pos(':', LLine);
    if LColPos > 0 then
    begin
      LKey := Copy(LLine, 1, LColPos - 1);
      LVal := Copy(LLine, LColPos + 1, MaxInt);
      AFrame.SetHeader(LKey, LVal);
      if LKey = 'content-length' then
        LContentLen := StrToIntDef(LVal, -1);
    end;
  end;

  // Extract body
  if LContentLen >= 0 then
  begin
    LBodyEnd := LBodyStart + LContentLen;
    if LBodyEnd >= Length(AData) then
    begin
      AFrame.Free;
      AFrame := nil;
      Exit;  // body or NULL terminator not yet buffered
    end;
  end
  else
    LBodyEnd := LNullPos;

  SetLength(AFrame.Body, LBodyEnd - LBodyStart);
  if LBodyEnd > LBodyStart then
    Move(AData[LBodyStart], AFrame.Body[0], LBodyEnd - LBodyStart);

  // When content-length is used the real NULL terminator sits at LBodyEnd
  // (not at LNullPos, which may have been an embedded NULL inside the body).
  if LContentLen >= 0 then
    AOffset := LBodyEnd + 1
  else
    AOffset := LNullPos + 1;
  Result := True;
end;

end.
