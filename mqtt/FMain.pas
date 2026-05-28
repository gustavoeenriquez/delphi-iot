unit FMain;

interface

uses
  Winapi.Windows, Winapi.Messages,
  System.SysUtils, System.Classes,
  Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs,
  Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.ComCtrls,
  MQTT.Types, MQTT.Broker, MQTT.Client;

type
  TFrmMain = class(TForm)
    // Layout
    pnlLeft:   TPanel;
    splMain:   TSplitter;
    pnlRight:  TPanel;
    // Broker
    grpBroker:    TGroupBox;
    lblBrokerPort: TLabel;
    edtBrokerPort: TEdit;
    btnBrokerStart: TButton;
    btnBrokerStop:  TButton;
    lblBrokerStatus: TLabel;
    grpBrokerLog: TGroupBox;
    mBrokerLog:   TMemo;
    // Client - Connection
    grpConnect:    TGroupBox;
    lblHost:       TLabel;
    edtHost:       TEdit;
    lblClientPort: TLabel;
    edtClientPort: TEdit;
    lblClientID:   TLabel;
    edtClientID:   TEdit;
    btnConnect:    TButton;
    btnDisconnect: TButton;
    lblClientStatus: TLabel;
    // Client - Subscribe
    grpSubscribe:  TGroupBox;
    lblSubFilter:  TLabel;
    edtSubTopic:   TEdit;
    lblSubQoS:     TLabel;
    cbSubQoS:      TComboBox;
    btnSubscribe:  TButton;
    btnUnsubscribe: TButton;
    // Client - Publish
    grpPublish:    TGroupBox;
    lblPubTopic:   TLabel;
    edtPubTopic:   TEdit;
    lblPubPayload: TLabel;
    edtPubPayload: TEdit;
    lblPubQoS:     TLabel;
    cbPubQoS:      TComboBox;
    chkRetain:     TCheckBox;
    btnPublish:    TButton;
    // Client - Messages
    grpMessages:   TGroupBox;
    mMessages:     TMemo;
    // Broker counter labels
    lblClients:    TLabel;
    // Buttons clear
    btnClearBroker: TButton;
    btnClearClient: TButton;

    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure btnBrokerStartClick(Sender: TObject);
    procedure btnBrokerStopClick(Sender: TObject);
    procedure btnClearBrokerClick(Sender: TObject);
    procedure btnConnectClick(Sender: TObject);
    procedure btnDisconnectClick(Sender: TObject);
    procedure btnSubscribeClick(Sender: TObject);
    procedure btnUnsubscribeClick(Sender: TObject);
    procedure btnPublishClick(Sender: TObject);
    procedure btnClearClientClick(Sender: TObject);
  private
    FBroker:      TMQTTBroker;
    FClient:      TMQTTClient;
    FClientCount: Integer;
    procedure SetupBrokerCallbacks;
    procedure SetupClientCallbacks;
    procedure SetClientConnectedState(AConnected: Boolean);
    procedure AppendLog(AMemo: TMemo; const AMsg: string);
  end;

var
  FrmMain: TFrmMain;

implementation

{$R *.dfm}

procedure TFrmMain.FormCreate(Sender: TObject);
begin
  FBroker := TMQTTBroker.Create;
  FClient := TMQTTClient.Create;
  SetupBrokerCallbacks;
  SetupClientCallbacks;
  FClientCount := 0;
end;

procedure TFrmMain.FormDestroy(Sender: TObject);
begin
  // Nil callbacks first so no queued closures touch freed controls
  FBroker.OnLog        := nil;
  FBroker.OnConnect    := nil;
  FBroker.OnDisconnect := nil;
  FBroker.OnMessage    := nil;
  FClient.OnLog        := nil;
  FClient.OnConnect    := nil;
  FClient.OnDisconnect := nil;
  FClient.OnMessage    := nil;

  if FClient.Connected then
    FClient.Disconnect;
  FBroker.Stop;

  // Flush TThread.Queue callbacks queued before nil assignment
  Application.ProcessMessages;

  FreeAndNil(FClient);
  FreeAndNil(FBroker);
end;

procedure TFrmMain.SetupBrokerCallbacks;
begin
  FBroker.OnLog := procedure(const AMsg: string)
    begin
      TThread.Queue(nil, procedure
      begin
        AppendLog(mBrokerLog, AMsg);
      end);
    end;

  FBroker.OnConnect := procedure(const AClientID: string)
    begin
      TThread.Queue(nil, procedure
      begin
        Inc(FClientCount);
        lblClients.Caption := Format('Clientes conectados: %d', [FClientCount]);
        AppendLog(mBrokerLog, Format('(+) Cliente conectado: %s', [AClientID]));
      end);
    end;

  FBroker.OnDisconnect := procedure(const AClientID: string)
    begin
      TThread.Queue(nil, procedure
      begin
        if FClientCount > 0 then Dec(FClientCount);
        lblClients.Caption := Format('Clientes conectados: %d', [FClientCount]);
        AppendLog(mBrokerLog, Format('(-) Cliente desconectado: %s', [AClientID]));
      end);
    end;

  FBroker.OnMessage := procedure(const AClientID, ATopic: string;
                                  const APayload: TBytes; AQoS: TMQTTQoS)
    begin
      TThread.Queue(nil, procedure
      begin
        AppendLog(mBrokerLog, Format('[%s] %s → %s (qos%d)',
          [AClientID, ATopic, TEncoding.UTF8.GetString(APayload), Byte(AQoS)]));
      end);
    end;

  FBroker.OnSubscribe := procedure(const AClientID, ATopic: string; AQoS: TMQTTQoS)
    begin
      TThread.Queue(nil, procedure
      begin
        AppendLog(mBrokerLog, Format('[%s] SUBSCRIBE %s (qos%d)',
          [AClientID, ATopic, Byte(AQoS)]));
      end);
    end;
end;

procedure TFrmMain.SetupClientCallbacks;
begin
  FClient.OnLog := procedure(const AMsg: string)
    begin
      TThread.Queue(nil, procedure
      begin
        AppendLog(mMessages, '  ' + AMsg);
      end);
    end;

  FClient.OnConnect := procedure(ASessionPresent: Boolean)
    begin
      TThread.Queue(nil, procedure
      begin
        SetClientConnectedState(True);
        AppendLog(mMessages, Format('=== Conectado (session_present=%s) ===',
          [BoolToStr(ASessionPresent, True)]));
      end);
    end;

  FClient.OnDisconnect := procedure(const AReason: string)
    begin
      TThread.Queue(nil, procedure
      begin
        SetClientConnectedState(False);
        AppendLog(mMessages, '=== Desconectado: ' + AReason + ' ===');
      end);
    end;

  FClient.OnMessage := procedure(const ATopic: string; const APayload: TBytes;
                                  AQoS: TMQTTQoS; ARetain: Boolean)
    begin
      TThread.Queue(nil, procedure
      var
        LMark: string;
      begin
        LMark := '';
        if ARetain then LMark := ' [RETAINED]';
        AppendLog(mMessages, Format('► [qos%d%s] %s: %s',
          [Byte(AQoS), LMark, ATopic, TEncoding.UTF8.GetString(APayload)]));
      end);
    end;
end;

procedure TFrmMain.SetClientConnectedState(AConnected: Boolean);
begin
  btnConnect.Enabled    := not AConnected;
  btnDisconnect.Enabled := AConnected;
  btnSubscribe.Enabled  := AConnected;
  btnUnsubscribe.Enabled:= AConnected;
  btnPublish.Enabled    := AConnected;
  edtHost.Enabled       := not AConnected;
  edtClientPort.Enabled := not AConnected;
  edtClientID.Enabled   := not AConnected;

  if AConnected then
  begin
    lblClientStatus.Caption    := 'Conectado';
    lblClientStatus.Font.Color := clGreen;
  end else
  begin
    lblClientStatus.Caption    := 'Desconectado';
    lblClientStatus.Font.Color := clRed;
  end;
end;

procedure TFrmMain.AppendLog(AMemo: TMemo; const AMsg: string);
begin
  if AMemo = nil then Exit;
  AMemo.Lines.Add(AMsg);
  if AMemo.Lines.Count > 1000 then
    AMemo.Lines.Delete(0);
  SendMessage(AMemo.Handle, WM_VSCROLL, SB_BOTTOM, 0);
end;

{ Broker events }

procedure TFrmMain.btnBrokerStartClick(Sender: TObject);
var
  LPort: Integer;
begin
  LPort := StrToIntDef(edtBrokerPort.Text, MQTT_DEFAULT_PORT);
  try
    FBroker.Start(LPort);
    btnBrokerStart.Enabled   := False;
    btnBrokerStop.Enabled    := True;
    edtBrokerPort.Enabled    := False;
    FClientCount             := 0;
    lblClients.Caption       := 'Clientes conectados: 0';
    lblBrokerStatus.Caption  := Format('Escuchando en puerto %d', [LPort]);
    lblBrokerStatus.Font.Color := clGreen;
  except
    on E: Exception do
      ShowMessage('Error al iniciar broker: ' + E.Message);
  end;
end;

procedure TFrmMain.btnBrokerStopClick(Sender: TObject);
begin
  FBroker.Stop;
  btnBrokerStart.Enabled   := True;
  btnBrokerStop.Enabled    := False;
  edtBrokerPort.Enabled    := True;
  FClientCount             := 0;
  lblClients.Caption       := 'Clientes conectados: 0';
  lblBrokerStatus.Caption  := 'Detenido';
  lblBrokerStatus.Font.Color := clRed;
end;

procedure TFrmMain.btnClearBrokerClick(Sender: TObject);
begin
  mBrokerLog.Clear;
end;

{ Client events }

procedure TFrmMain.btnConnectClick(Sender: TObject);
var
  LOpts: TMQTTConnectOptions;
begin
  LOpts.Clear;
  LOpts.ClientID   := edtClientID.Text;
  LOpts.KeepAlive  := 60;
  LOpts.CleanStart := True;

  btnConnect.Enabled := False;
  Screen.Cursor      := crHourGlass;
  try
    FClient.Connect(edtHost.Text, StrToIntDef(edtClientPort.Text, 1883), LOpts);
  except
    on E: Exception do
    begin
      btnConnect.Enabled := True;
      ShowMessage('Error de conexión: ' + E.Message);
    end;
  end;
  Screen.Cursor := crDefault;
end;

procedure TFrmMain.btnDisconnectClick(Sender: TObject);
begin
  FClient.Disconnect;
end;

procedure TFrmMain.btnSubscribeClick(Sender: TObject);
var
  LFilter: string;
  LQoS:    TMQTTQoS;
begin
  LFilter := Trim(edtSubTopic.Text);
  if LFilter = '' then
  begin
    ShowMessage('Ingresa un filtro de topic.');
    Exit;
  end;
  LQoS := TMQTTQoS(cbSubQoS.ItemIndex);
  FClient.Subscribe([LFilter], LQoS);
  AppendLog(mMessages, Format('SUBSCRIBE enviado: %s (qos%d)', [LFilter, Byte(LQoS)]));
end;

procedure TFrmMain.btnUnsubscribeClick(Sender: TObject);
var
  LFilter: string;
begin
  LFilter := Trim(edtSubTopic.Text);
  if LFilter = '' then Exit;
  FClient.Unsubscribe([LFilter]);
  AppendLog(mMessages, 'UNSUBSCRIBE enviado: ' + LFilter);
end;

procedure TFrmMain.btnPublishClick(Sender: TObject);
var
  LTopic:   string;
  LPayload: string;
  LQoS:     TMQTTQoS;
begin
  LTopic   := Trim(edtPubTopic.Text);
  LPayload := edtPubPayload.Text;
  if LTopic = '' then
  begin
    ShowMessage('Ingresa un topic para publicar.');
    Exit;
  end;
  LQoS := TMQTTQoS(cbPubQoS.ItemIndex);
  FClient.PublishString(LTopic, LPayload, LQoS, chkRetain.Checked);
end;

procedure TFrmMain.btnClearClientClick(Sender: TObject);
begin
  mMessages.Clear;
end;

end.
