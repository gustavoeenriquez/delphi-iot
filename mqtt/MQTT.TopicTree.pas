unit MQTT.TopicTree;

interface

uses
  System.SysUtils, System.Classes,
  System.Generics.Collections, System.SyncObjs,
  MQTT.Types;

type
  TMQTTSubscriber = record
    ClientID:          string;
    QoS:               TMQTTQoS;
    NoLocal:           Boolean;
    RetainAsPublished: Boolean;
    RetainHandling:    Byte;
  end;

  TTopicMatchCallback = reference to procedure(const ASub: TMQTTSubscriber);

  TMQTTTopicNode = class
  public
    Children:      TObjectDictionary<string, TMQTTTopicNode>;
    Subscribers:   TList<TMQTTSubscriber>;
    HasRetained:   Boolean;
    RetainedData:  TBytes;
    RetainedTopic: string;
    constructor Create;
    destructor Destroy; override;
  end;

  TMQTTTopicTree = class
  private
    FRoot: TMQTTTopicNode;
    FLock: TCriticalSection;
    function  GetOrCreate(const AParts: TArray<string>): TMQTTTopicNode;
    function  FindNode(const AParts: TArray<string>): TMQTTTopicNode;
    procedure MatchNode(ANode: TMQTTTopicNode; const AParts: TArray<string>;
                        AIdx: Integer; ACallback: TTopicMatchCallback);
    procedure CollectRetained(ANode: TMQTTTopicNode; const AParts: TArray<string>;
                              AIdx: Integer; AList: TList<TPair<string, TBytes>>);
    procedure RemoveFromNode(ANode: TMQTTTopicNode; const AClientID: string);
  public
    constructor Create;
    destructor Destroy; override;

    procedure Subscribe(const AClientID: string; const ASub: TMQTTSubscription);
    procedure Unsubscribe(const ATopic, AClientID: string);
    procedure UnsubscribeAll(const AClientID: string);
    // Returns True when AClientID was already subscribed (re-subscribe, not new)
    function  IsSubscribed(const ATopic, AClientID: string): Boolean;
    procedure Publish(const ATopic: string; ACallback: TTopicMatchCallback);
    procedure SetRetained(const ATopic: string; const APayload: TBytes);
    procedure GetRetainedFor(const AFilter: string; AList: TList<TPair<string, TBytes>>);

    class function Parts(const ATopic: string): TArray<string>;
    class function IsValidFilter(const ATopic: string): Boolean;
    class function IsValidName(const ATopic: string): Boolean;
    class function Matches(const AFilter, ATopic: string): Boolean;
  end;

implementation

{ TMQTTTopicNode }

constructor TMQTTTopicNode.Create;
begin
  inherited;
  Children    := TObjectDictionary<string, TMQTTTopicNode>.Create([doOwnsValues]);
  Subscribers := TList<TMQTTSubscriber>.Create;
end;

destructor TMQTTTopicNode.Destroy;
begin
  Children.Free;
  Subscribers.Free;
  inherited;
end;

{ TMQTTTopicTree }

constructor TMQTTTopicTree.Create;
begin
  inherited;
  FRoot := TMQTTTopicNode.Create;
  FLock := TCriticalSection.Create;
end;

destructor TMQTTTopicTree.Destroy;
begin
  FRoot.Free;
  FLock.Free;
  inherited;
end;

class function TMQTTTopicTree.Parts(const ATopic: string): TArray<string>;
begin
  Result := ATopic.Split(['/']);
end;

class function TMQTTTopicTree.IsValidFilter(const ATopic: string): Boolean;
var
  P: TArray<string>;
  I: Integer;
begin
  Result := False;
  if ATopic = '' then Exit;
  P := Parts(ATopic);
  for I := 0 to High(P) do
  begin
    if P[I] = '#' then
    begin
      Result := I = High(P);
      Exit;
    end;
    if P[I].Contains('#') then Exit;
    if (P[I] <> '+') and P[I].Contains('+') then Exit;
  end;
  Result := True;
end;

class function TMQTTTopicTree.IsValidName(const ATopic: string): Boolean;
begin
  Result := (ATopic <> '') and
            not ATopic.Contains('#') and
            not ATopic.Contains('+');
end;

class function TMQTTTopicTree.Matches(const AFilter, ATopic: string): Boolean;
var
  FP, TP: TArray<string>;
  I: Integer;
begin
  FP := Parts(AFilter);
  TP := Parts(ATopic);
  Result := False;
  for I := 0 to High(FP) do
  begin
    if FP[I] = '#' then begin Result := True; Exit; end;
    if I >= Length(TP)  then Exit;
    if (FP[I] <> '+') and (FP[I] <> TP[I]) then Exit;
  end;
  Result := Length(FP) = Length(TP);
end;

function TMQTTTopicTree.GetOrCreate(const AParts: TArray<string>): TMQTTTopicNode;
var
  LCur:   TMQTTTopicNode;
  LChild: TMQTTTopicNode;
  LPart:  string;
begin
  LCur := FRoot;
  for LPart in AParts do
  begin
    if not LCur.Children.TryGetValue(LPart, LChild) then
    begin
      LChild := TMQTTTopicNode.Create;
      LCur.Children.Add(LPart, LChild);
    end;
    LCur := LChild;
  end;
  Result := LCur;
end;

function TMQTTTopicTree.FindNode(const AParts: TArray<string>): TMQTTTopicNode;
var
  LCur:   TMQTTTopicNode;
  LChild: TMQTTTopicNode;
  LPart:  string;
begin
  LCur := FRoot;
  for LPart in AParts do
  begin
    if not LCur.Children.TryGetValue(LPart, LChild) then Exit(nil);
    LCur := LChild;
  end;
  Result := LCur;
end;

function TMQTTTopicTree.IsSubscribed(const ATopic, AClientID: string): Boolean;
var
  LNode: TMQTTTopicNode;
  I: Integer;
begin
  Result := False;
  FLock.Enter;
  try
    LNode := FindNode(Parts(ATopic));
    if LNode = nil then Exit;
    for I := 0 to LNode.Subscribers.Count - 1 do
      if LNode.Subscribers[I].ClientID = AClientID then
        Exit(True);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTTopicTree.Subscribe(const AClientID: string; const ASub: TMQTTSubscription);
var
  LNode: TMQTTTopicNode;
  LRec:  TMQTTSubscriber;
  I:     Integer;
begin
  FLock.Enter;
  try
    LNode := GetOrCreate(Parts(ASub.Topic));
    // Build subscriber record from subscription options
    LRec.ClientID          := AClientID;
    LRec.QoS               := ASub.QoS;
    LRec.NoLocal           := ASub.NoLocal;
    LRec.RetainAsPublished := ASub.RetainAsPublished;
    LRec.RetainHandling    := ASub.RetainHandling;
    // Update existing or add new
    for I := 0 to LNode.Subscribers.Count - 1 do
      if LNode.Subscribers[I].ClientID = AClientID then
      begin
        LNode.Subscribers[I] := LRec;
        Exit;
      end;
    LNode.Subscribers.Add(LRec);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTTopicTree.Unsubscribe(const ATopic, AClientID: string);
var
  LNode: TMQTTTopicNode;
  I:     Integer;
begin
  FLock.Enter;
  try
    LNode := FindNode(Parts(ATopic));
    if LNode = nil then Exit;
    for I := LNode.Subscribers.Count - 1 downto 0 do
      if LNode.Subscribers[I].ClientID = AClientID then
      begin
        LNode.Subscribers.Delete(I);
        Break;
      end;
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTTopicTree.RemoveFromNode(ANode: TMQTTTopicNode; const AClientID: string);
var
  I:      Integer;
  LChild: TMQTTTopicNode;
begin
  for I := ANode.Subscribers.Count - 1 downto 0 do
    if ANode.Subscribers[I].ClientID = AClientID then
      ANode.Subscribers.Delete(I);
  for LChild in ANode.Children.Values do
    RemoveFromNode(LChild, AClientID);
end;

procedure TMQTTTopicTree.UnsubscribeAll(const AClientID: string);
begin
  FLock.Enter;
  try
    RemoveFromNode(FRoot, AClientID);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTTopicTree.MatchNode(ANode: TMQTTTopicNode; const AParts: TArray<string>;
                                    AIdx: Integer; ACallback: TTopicMatchCallback);
var
  LSub:   TMQTTSubscriber;
  LChild: TMQTTTopicNode;
begin
  if AIdx >= Length(AParts) then
  begin
    for LSub in ANode.Subscribers do
      ACallback(LSub);
    if ANode.Children.TryGetValue('#', LChild) then
      for LSub in LChild.Subscribers do
        ACallback(LSub);
    Exit;
  end;

  if ANode.Children.TryGetValue(AParts[AIdx], LChild) then
    MatchNode(LChild, AParts, AIdx + 1, ACallback);

  if ANode.Children.TryGetValue('+', LChild) then
    MatchNode(LChild, AParts, AIdx + 1, ACallback);

  if ANode.Children.TryGetValue('#', LChild) then
    for LSub in LChild.Subscribers do
      ACallback(LSub);
end;

procedure TMQTTTopicTree.Publish(const ATopic: string; ACallback: TTopicMatchCallback);
begin
  FLock.Enter;
  try
    MatchNode(FRoot, Parts(ATopic), 0, ACallback);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTTopicTree.SetRetained(const ATopic: string; const APayload: TBytes);
var
  LNode: TMQTTTopicNode;
begin
  FLock.Enter;
  try
    LNode := GetOrCreate(Parts(ATopic));
    if Length(APayload) = 0 then
    begin
      LNode.HasRetained  := False;
      LNode.RetainedData := nil;
    end else
    begin
      LNode.HasRetained   := True;
      LNode.RetainedData  := APayload;
      LNode.RetainedTopic := ATopic;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTTopicTree.CollectRetained(ANode: TMQTTTopicNode; const AParts: TArray<string>;
                                          AIdx: Integer; AList: TList<TPair<string, TBytes>>);
var
  LChild: TMQTTTopicNode;
begin
  if AIdx >= Length(AParts) then
  begin
    if ANode.HasRetained then
      AList.Add(TPair<string, TBytes>.Create(ANode.RetainedTopic, ANode.RetainedData));
    Exit;
  end;

  if AParts[AIdx] = '#' then
  begin
    if ANode.HasRetained then
      AList.Add(TPair<string, TBytes>.Create(ANode.RetainedTopic, ANode.RetainedData));
    for LChild in ANode.Children.Values do
      CollectRetained(LChild, AParts, AIdx, AList);
    Exit;
  end;

  if AParts[AIdx] = '+' then
  begin
    for LChild in ANode.Children.Values do
      CollectRetained(LChild, AParts, AIdx + 1, AList);
  end else
  if ANode.Children.TryGetValue(AParts[AIdx], LChild) then
    CollectRetained(LChild, AParts, AIdx + 1, AList);
end;

procedure TMQTTTopicTree.GetRetainedFor(const AFilter: string; AList: TList<TPair<string, TBytes>>);
begin
  FLock.Enter;
  try
    CollectRetained(FRoot, Parts(AFilter), 0, AList);
  finally
    FLock.Leave;
  end;
end;

end.
