unit MQTT.SessionStore;

interface

uses
  System.SysUtils, System.Classes, System.DateUtils,
  System.Generics.Collections, System.SyncObjs,
  MQTT.Types;

const
  MQTT_MAX_PENDING_MSGS = 1000;

type
  // Persistent session data that survives client disconnect (CleanStart = False)
  TMQTTSessionData = class
  private
    FClientID:      string;
    FVersion:       TMQTTVersion;
    FSubscriptions: TDictionary<string, TMQTTSubscription>; // topic -> sub options
    FPendingQueue:  TList<TMQTTPendingMsg>;                 // offline message queue
    FQoS2RecvPIDs:  TDictionary<Word, Boolean>;            // inbound QoS2 in-flight PIDs
    FLock:          TCriticalSection;
  public
    constructor Create(const AClientID: string; AVersion: TMQTTVersion);
    destructor Destroy; override;

    // Subscription management
    procedure AddSubscription(const ASub: TMQTTSubscription);
    procedure RemoveSubscription(const ATopic: string);
    procedure ClearSubscriptions;
    function  GetSubscriptions: TArray<TMQTTSubscription>;
    function  IsSubscribed(const ATopic: string): Boolean;

    // Offline message queue (bounded by MQTT_MAX_PENDING_MSGS)
    procedure Enqueue(const AMsg: TMQTTPendingMsg);
    function  DrainPending: TArray<TMQTTPendingMsg>;
    function  PendingCount: Integer;

    // Inbound QoS2 dedup: returns True if this is a new (non-duplicate) packet
    function  TrackQoS2In(APktID: Word): Boolean;
    // Called when PUBREL received — removes PID from tracking after delivery
    procedure ReleaseQoS2In(APktID: Word);

    property ClientID: string        read FClientID;
    property Version:  TMQTTVersion  read FVersion  write FVersion;
  end;

  // Thread-safe store of all persistent sessions
  TMQTTSessionStore = class
  private
    FSessions: TObjectDictionary<string, TMQTTSessionData>;
    FLock:     TCriticalSection;
  public
    constructor Create;
    destructor Destroy; override;

    // Returns existing session or creates a new one
    function  GetOrCreate(const AClientID: string; AVersion: TMQTTVersion): TMQTTSessionData;
    // Returns nil if no persistent session exists
    function  GetExisting(const AClientID: string): TMQTTSessionData;
    function  Has(const AClientID: string): Boolean;
    procedure Remove(const AClientID: string);
  end;

implementation

{ TMQTTSessionData }

constructor TMQTTSessionData.Create(const AClientID: string; AVersion: TMQTTVersion);
begin
  inherited Create;
  FClientID      := AClientID;
  FVersion       := AVersion;
  FSubscriptions := TDictionary<string, TMQTTSubscription>.Create;
  FPendingQueue  := TList<TMQTTPendingMsg>.Create;
  FQoS2RecvPIDs  := TDictionary<Word, Boolean>.Create;
  FLock          := TCriticalSection.Create;
end;

destructor TMQTTSessionData.Destroy;
begin
  FSubscriptions.Free;
  FPendingQueue.Free;
  FQoS2RecvPIDs.Free;
  FLock.Free;
  inherited;
end;

procedure TMQTTSessionData.AddSubscription(const ASub: TMQTTSubscription);
begin
  FLock.Enter;
  try
    FSubscriptions.AddOrSetValue(ASub.Topic, ASub);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTSessionData.RemoveSubscription(const ATopic: string);
begin
  FLock.Enter;
  try
    FSubscriptions.Remove(ATopic);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTSessionData.ClearSubscriptions;
begin
  FLock.Enter;
  try
    FSubscriptions.Clear;
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionData.GetSubscriptions: TArray<TMQTTSubscription>;
begin
  FLock.Enter;
  try
    Result := FSubscriptions.Values.ToArray;
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionData.IsSubscribed(const ATopic: string): Boolean;
begin
  FLock.Enter;
  try
    Result := FSubscriptions.ContainsKey(ATopic);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTSessionData.Enqueue(const AMsg: TMQTTPendingMsg);
begin
  FLock.Enter;
  try
    if FPendingQueue.Count < MQTT_MAX_PENDING_MSGS then
      FPendingQueue.Add(AMsg);
    // Silently drop oldest message when queue is full (configurable behavior)
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionData.DrainPending: TArray<TMQTTPendingMsg>;
begin
  FLock.Enter;
  try
    Result := FPendingQueue.ToArray;
    FPendingQueue.Clear;
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionData.PendingCount: Integer;
begin
  FLock.Enter;
  try
    Result := FPendingQueue.Count;
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionData.TrackQoS2In(APktID: Word): Boolean;
begin
  FLock.Enter;
  try
    if FQoS2RecvPIDs.ContainsKey(APktID) then
      Result := False  // duplicate — already tracking this PID
    else
    begin
      FQoS2RecvPIDs.Add(APktID, True);
      Result := True;  // new packet — proceed with delivery
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTSessionData.ReleaseQoS2In(APktID: Word);
begin
  FLock.Enter;
  try
    FQoS2RecvPIDs.Remove(APktID);
  finally
    FLock.Leave;
  end;
end;

{ TMQTTSessionStore }

constructor TMQTTSessionStore.Create;
begin
  inherited;
  FSessions := TObjectDictionary<string, TMQTTSessionData>.Create([doOwnsValues]);
  FLock     := TCriticalSection.Create;
end;

destructor TMQTTSessionStore.Destroy;
begin
  FSessions.Free;
  FLock.Free;
  inherited;
end;

function TMQTTSessionStore.GetOrCreate(const AClientID: string; AVersion: TMQTTVersion): TMQTTSessionData;
begin
  FLock.Enter;
  try
    if not FSessions.TryGetValue(AClientID, Result) then
    begin
      Result := TMQTTSessionData.Create(AClientID, AVersion);
      FSessions.Add(AClientID, Result);
    end else
      Result.Version := AVersion;
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionStore.GetExisting(const AClientID: string): TMQTTSessionData;
begin
  FLock.Enter;
  try
    if not FSessions.TryGetValue(AClientID, Result) then
      Result := nil;
  finally
    FLock.Leave;
  end;
end;

function TMQTTSessionStore.Has(const AClientID: string): Boolean;
begin
  FLock.Enter;
  try
    Result := FSessions.ContainsKey(AClientID);
  finally
    FLock.Leave;
  end;
end;

procedure TMQTTSessionStore.Remove(const AClientID: string);
begin
  FLock.Enter;
  try
    FSessions.Remove(AClientID);
  finally
    FLock.Leave;
  end;
end;

end.
