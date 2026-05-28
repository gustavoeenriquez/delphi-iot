unit JSON.Helper;

(*
  Fluent JSON helper built on top of System.JSON (no extra dependencies).

  Components:
    TJSONNav     — lightweight read-only navigation wrapper (record, no ownership)
    TJSONDoc     — owns a parsed JSON tree; exposes root as TJSONNav
    TJSONBuilder — fluent builder that assembles a TJSONValue tree and serializes it
*)

interface

uses
  System.SysUtils,
  System.Generics.Collections,
  System.JSON;

type
  // ── Navigation / extraction wrapper (record – no ownership) ──────────────────
  TJSONNav = record
  private
    FNode: TJSONValue;
  public
    class function Wrap(ANode: TJSONValue): TJSONNav; static;

    // Traverse
    function Get(const AKey: string): TJSONNav; overload;   // object field
    function Get(AIndex: Integer): TJSONNav; overload;       // array element

    // Extraction (all return ADefault when node is missing / wrong type)
    function AsString(const ADefault: string = ''): string;
    function AsFloat(ADefault: Double = 0.0): Double;
    function AsInt(ADefault: Integer = 0): Integer;
    function AsInt64(ADefault: Int64 = 0): Int64;
    function AsBool(ADefault: Boolean = False): Boolean;

    // Introspection
    function IsNull: Boolean;
    function IsValid: Boolean;   // False when path was not found (FNode = nil)
    function IsObject: Boolean;
    function IsArray: Boolean;
    function Count: Integer;     // array / object element count
    function Keys: TArray<string>;

    // Re-serialize this subtree
    function ToJSON: string;

    property Raw: TJSONValue read FNode;
  end;

  // ── Owned document ────────────────────────────────────────────────────────────
  TJSONDoc = class
  private
    FRoot: TJSONValue;
  public
    constructor Create(const AJSON: string);
    destructor Destroy; override;
    function Root: TJSONNav;
    function ToJSON: string;
  end;

  // ── Fluent builder ────────────────────────────────────────────────────────────
  TJSONBuilder = class
  private
    type
      TBuildFrame = record
        IsArray:   Boolean;
        Container: TJSONValue;
      end;
    var
      FRoot:   TJSONValue;
      FStack:  TStack<TBuildFrame>;
      FKey:    string;
      FHasKey: Boolean;
    procedure AddValue(AVal: TJSONValue);
    procedure PushFrame(AIsArray: Boolean; AContainer: TJSONValue);
  public
    constructor Create;
    destructor Destroy; override;

    function BeginObj: TJSONBuilder;
    function EndObj: TJSONBuilder;
    function BeginArr: TJSONBuilder;
    function EndArr: TJSONBuilder;
    function Key(const AKey: string): TJSONBuilder;
    function Str(const AVal: string): TJSONBuilder;
    function Num(AVal: Double): TJSONBuilder; overload;
    function Num(AVal: Int64): TJSONBuilder; overload;
    function Bool_(AVal: Boolean): TJSONBuilder;
    function Null_: TJSONBuilder;

    function Build: string;
  end;

implementation

// ── TJSONNav ──────────────────────────────────────────────────────────────────

class function TJSONNav.Wrap(ANode: TJSONValue): TJSONNav;
begin
  Result.FNode := ANode;
end;

function TJSONNav.Get(const AKey: string): TJSONNav;
begin
  Result.FNode := nil;
  if FNode is TJSONObject then
    Result.FNode := TJSONObject(FNode).GetValue(AKey);
end;

function TJSONNav.Get(AIndex: Integer): TJSONNav;
var LA: TJSONArray;
begin
  Result.FNode := nil;
  if FNode is TJSONArray then
  begin
    LA := TJSONArray(FNode);
    if (AIndex >= 0) and (AIndex < LA.Count) then
      Result.FNode := LA.Items[AIndex];
  end;
end;

function TJSONNav.AsString(const ADefault: string): string;
begin
  if not Assigned(FNode) or (FNode is TJSONNull) then Exit(ADefault);
  Result := FNode.Value;  // TJSONValue.Value: inner string without outer quotes
end;

function TJSONNav.AsFloat(ADefault: Double): Double;
begin
  if FNode is TJSONNumber then
    Result := TJSONNumber(FNode).AsDouble
  else
    Result := ADefault;
end;

function TJSONNav.AsInt(ADefault: Integer): Integer;
begin
  if FNode is TJSONNumber then
    Result := TJSONNumber(FNode).AsInt
  else
    Result := ADefault;
end;

function TJSONNav.AsInt64(ADefault: Int64): Int64;
begin
  if FNode is TJSONNumber then
    Result := TJSONNumber(FNode).AsInt64
  else
    Result := ADefault;
end;

function TJSONNav.AsBool(ADefault: Boolean): Boolean;
begin
  if FNode is TJSONBool then
    Result := TJSONBool(FNode).AsBoolean
  else
    Result := ADefault;
end;

function TJSONNav.IsNull: Boolean;
begin
  Result := not Assigned(FNode) or (FNode is TJSONNull);
end;

function TJSONNav.IsValid: Boolean;
begin
  Result := Assigned(FNode);
end;

function TJSONNav.IsObject: Boolean;
begin
  Result := FNode is TJSONObject;
end;

function TJSONNav.IsArray: Boolean;
begin
  Result := FNode is TJSONArray;
end;

function TJSONNav.Count: Integer;
begin
  if FNode is TJSONArray  then Result := TJSONArray(FNode).Count
  else if FNode is TJSONObject then Result := TJSONObject(FNode).Count
  else Result := 0;
end;

function TJSONNav.Keys: TArray<string>;
var LObj: TJSONObject; I: Integer;
begin
  if not (FNode is TJSONObject) then Exit(nil);
  LObj := TJSONObject(FNode);
  SetLength(Result, LObj.Count);
  for I := 0 to LObj.Count - 1 do
    Result[I] := LObj.Pairs[I].JsonString.Value;
end;

function TJSONNav.ToJSON: string;
begin
  if Assigned(FNode) then Result := FNode.ToJSON
  else Result := 'null';
end;

// ── TJSONDoc ──────────────────────────────────────────────────────────────────

constructor TJSONDoc.Create(const AJSON: string);
begin
  inherited Create;
  // UseBool=True: parse true/false as TJSONBool, not TJSONString
  FRoot := TJSONObject.ParseJSONValue(AJSON, True);
end;

destructor TJSONDoc.Destroy;
begin
  FRoot.Free;
  inherited;
end;

function TJSONDoc.Root: TJSONNav;
begin
  Result := TJSONNav.Wrap(FRoot);
end;

function TJSONDoc.ToJSON: string;
begin
  if Assigned(FRoot) then Result := FRoot.ToJSON
  else Result := '';
end;

// ── TJSONBuilder ──────────────────────────────────────────────────────────────

constructor TJSONBuilder.Create;
begin
  inherited Create;
  FStack  := TStack<TBuildFrame>.Create;
  FRoot   := nil;
  FHasKey := False;
end;

destructor TJSONBuilder.Destroy;
begin
  FRoot.Free;
  FStack.Free;
  inherited;
end;

procedure TJSONBuilder.AddValue(AVal: TJSONValue);
var LFrame: TBuildFrame;
begin
  if FStack.Count = 0 then
  begin
    FRoot := AVal;
  end
  else
  begin
    LFrame := FStack.Peek;
    if LFrame.IsArray then
      TJSONArray(LFrame.Container).AddElement(AVal)
    else
    begin
      TJSONObject(LFrame.Container).AddPair(FKey, AVal);
      FKey    := '';
      FHasKey := False;
    end;
  end;
end;

procedure TJSONBuilder.PushFrame(AIsArray: Boolean; AContainer: TJSONValue);
var LFrame: TBuildFrame;
begin
  AddValue(AContainer);
  LFrame.IsArray   := AIsArray;
  LFrame.Container := AContainer;
  FStack.Push(LFrame);
end;

function TJSONBuilder.BeginObj: TJSONBuilder;
begin
  PushFrame(False, TJSONObject.Create);
  Result := Self;
end;

function TJSONBuilder.EndObj: TJSONBuilder;
begin
  if FStack.Count > 0 then FStack.Pop;
  Result := Self;
end;

function TJSONBuilder.BeginArr: TJSONBuilder;
begin
  PushFrame(True, TJSONArray.Create);
  Result := Self;
end;

function TJSONBuilder.EndArr: TJSONBuilder;
begin
  if FStack.Count > 0 then FStack.Pop;
  Result := Self;
end;

function TJSONBuilder.Key(const AKey: string): TJSONBuilder;
begin
  FKey    := AKey;
  FHasKey := True;
  Result  := Self;
end;

function TJSONBuilder.Str(const AVal: string): TJSONBuilder;
begin
  AddValue(TJSONString.Create(AVal));
  Result := Self;
end;

function TJSONBuilder.Num(AVal: Double): TJSONBuilder;
var FS: TFormatSettings;
begin
  FS := TFormatSettings.Invariant;
  AddValue(TJSONNumber.Create(FloatToStrF(AVal, ffGeneral, 15, 0, FS)));
  Result := Self;
end;

function TJSONBuilder.Num(AVal: Int64): TJSONBuilder;
begin
  AddValue(TJSONNumber.Create(IntToStr(AVal)));
  Result := Self;
end;

function TJSONBuilder.Bool_(AVal: Boolean): TJSONBuilder;
begin
  AddValue(TJSONBool.Create(AVal));
  Result := Self;
end;

function TJSONBuilder.Null_: TJSONBuilder;
begin
  AddValue(TJSONNull.Create);
  Result := Self;
end;

function TJSONBuilder.Build: string;
begin
  if Assigned(FRoot) then Result := FRoot.ToJSON
  else Result := '';
end;

end.
