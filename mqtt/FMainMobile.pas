unit FMainMobile;

interface

uses
  System.SysUtils, System.UITypes, System.Classes,
  System.Threading, System.StrUtils,
  FMX.Types, FMX.Controls, FMX.Forms,
  FMX.StdCtrls, FMX.Edit, FMX.Memo, FMX.ScrollBox, FMX.Layouts,
  FMX.Controls.Presentation, FMX.ListBox,
  MQTT.Types, MQTT.Client;

type
  TFormMain = class(TForm)
    tbMain: TToolBar;
    lblTitle: TLabel;
    scbMain: TVertScrollBox;
    layoutContent: TLayout;
    lblConn: TLabel;
    edtHost: TEdit;
    edtPort: TEdit;
    edtClientID: TEdit;
    layoutBtns: TLayout;
    btnConnect: TButton;
    btnDisconnect: TButton;
    lblSub: TLabel;
    edtSubTopic: TEdit;
    btnSubscribe: TButton;
    lblPub: TLabel;
    edtPubTopic: TEdit;
    edtMessage: TEdit;
    layoutQoS: TLayout;
    lblQoS: TLabel;
    cboQoS: TComboBox;
    chkRetain: TCheckBox;
    btnPublish: TButton;
    lblLog: TLabel;
    memoLog: TMemo;
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure btnConnectClick(Sender: TObject);
    procedure btnDisconnectClick(Sender: TObject);
    procedure btnSubscribeClick(Sender: TObject);
    procedure btnPublishClick(Sender: TObject);
  private
    FClient: TMQTTClient;
    procedure SafeLog(const AMsg: string);
    procedure SetConnected(AConnected: Boolean);
  end;

var
  FormMain: TFormMain;

implementation

{$R *.fmx}

procedure TFormMain.FormCreate(Sender: TObject);
begin
  Randomize;
  FClient := TMQTTClient.Create;

  FClient.OnConnect := procedure(ASessionPresent: Boolean)
    begin
      var LMsg := '[CONNECTED] SessionPresent=' + BoolToStr(ASessionPresent, True);
      TThread.Queue(nil, procedure
        begin
          SafeLog(LMsg);
          SetConnected(True);
        end);
    end;

  FClient.OnDisconnect := procedure(const AReason: string)
    begin
      var LReason := AReason;
      TThread.Queue(nil, procedure
        begin
          SafeLog('[DISCONNECTED] ' + LReason);
          SetConnected(False);
        end);
    end;

  FClient.OnMessage := procedure(const ATopic: string; const APayload: TBytes;
                                  AQoS: TMQTTQoS; ARetain: Boolean)
    begin
      var LLine := Format('[MSG] %s%s Q%d: %s',
                          [ATopic,
                           IfThen(ARetain, ' [R]', ''),
                           Ord(AQoS),
                           TEncoding.UTF8.GetString(APayload)]);
      TThread.Queue(nil, procedure begin SafeLog(LLine) end);
    end;

  FClient.OnPublished := procedure(APacketID: Word)
    begin
      var LLine := Format('[ACK] pkt=%d', [APacketID]);
      TThread.Queue(nil, procedure begin SafeLog(LLine) end);
    end;

  FClient.AutoReconnect     := True;
  FClient.ReconnectDelay    := 3000;   // first retry after 3s
  FClient.ReconnectMaxDelay := 60000;  // cap at 60s

  edtClientID.Text := 'android-' + IntToStr(Random(9000) + 1000);
  SetConnected(False);
end;

procedure TFormMain.FormDestroy(Sender: TObject);
begin
  try
    if FClient.Connected then
      FClient.Disconnect;
  except
  end;
  FClient.Free;
end;

procedure TFormMain.SafeLog(const AMsg: string);
begin
  memoLog.Lines.Add(FormatDateTime('[hh:nn:ss] ', Now) + AMsg);
end;

procedure TFormMain.SetConnected(AConnected: Boolean);
begin
  btnConnect.Enabled    := not AConnected;
  btnDisconnect.Enabled := AConnected;
  btnSubscribe.Enabled  := AConnected;
  btnPublish.Enabled    := AConnected;
  edtHost.Enabled       := not AConnected;
  edtPort.Enabled       := not AConnected;
end;

procedure TFormMain.btnConnectClick(Sender: TObject);
begin
  var LHost     := edtHost.Text.Trim;
  var LPort     := StrToIntDef(edtPort.Text.Trim, 1883);
  var LClientID := edtClientID.Text.Trim;
  if LClientID = '' then
    LClientID := 'android-' + IntToStr(Random(9000) + 1000);

  btnConnect.Enabled := False;
  SafeLog('Connecting to ' + LHost + ':' + IntToStr(LPort) + '...');

  TTask.Run(procedure
    begin
      var LOptions: TMQTTConnectOptions;
      LOptions.Clear;
      LOptions.ClientID   := LClientID;
      LOptions.KeepAlive  := 60;
      LOptions.CleanStart := True;
      try
        FClient.Connect(LHost, LPort, LOptions);
      except
        on E: Exception do
        begin
          var LErr := E.Message;
          TThread.Queue(nil, procedure
            begin
              SafeLog('[ERROR] ' + LErr);
              SetConnected(False);
            end);
        end;
      end;
    end);
end;

procedure TFormMain.btnDisconnectClick(Sender: TObject);
begin
  btnDisconnect.Enabled := False;
  TTask.Run(procedure
    begin
      try
        FClient.Disconnect;
      except
      end;
    end);
end;

procedure TFormMain.btnSubscribeClick(Sender: TObject);
begin
  var LTopic := edtSubTopic.Text.Trim;
  if LTopic = '' then LTopic := '#';
  var LQoS := TMQTTQoS(cboQoS.ItemIndex);
  var LLine := '[SUBSCRIBED] ' + LTopic + ' QoS' + IntToStr(Ord(LQoS));
  TTask.Run(procedure
    begin
      try
        FClient.Subscribe([LTopic], LQoS);
        TThread.Queue(nil, procedure begin SafeLog(LLine) end);
      except
        on E: Exception do
        begin
          var LErr := E.Message;
          TThread.Queue(nil, procedure begin SafeLog('[SUB ERROR] ' + LErr) end);
        end;
      end;
    end);
end;

procedure TFormMain.btnPublishClick(Sender: TObject);
begin
  var LTopic  := edtPubTopic.Text.Trim;
  var LMsg    := edtMessage.Text;
  var LQoS    := TMQTTQoS(cboQoS.ItemIndex);
  var LRetain := chkRetain.IsChecked;
  if LTopic = '' then Exit;
  TTask.Run(procedure
    begin
      try
        FClient.PublishString(LTopic, LMsg, LQoS, LRetain);
      except
        on E: Exception do
        begin
          var LErr := E.Message;
          TThread.Queue(nil, procedure begin SafeLog('[PUB ERROR] ' + LErr) end);
        end;
      end;
    end);
end;

end.
