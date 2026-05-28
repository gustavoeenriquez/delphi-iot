object FrmMain: TFrmMain
  Left = 0
  Top = 0
  Caption = 'MQTT Demo — Broker + Cliente (Delphi 100%)'
  ClientHeight = 680
  ClientWidth = 1040
  Color = clBtnFace
  Font.Charset = DEFAULT_CHARSET
  Font.Color = clWindowText
  Font.Height = -12
  Font.Name = 'Segoe UI'
  Font.Style = []
  Position = poScreenCenter
  OnCreate = FormCreate
  OnDestroy = FormDestroy
  TextHeight = 15
  object pnlLeft: TPanel
    Left = 0
    Top = 0
    Width = 480
    Height = 680
    Align = alLeft
    BevelOuter = bvNone
    TabOrder = 0
    object grpBroker: TGroupBox
      Left = 8
      Top = 8
      Width = 464
      Height = 100
      Caption = ' Broker MQTT '
      TabOrder = 0
      object lblBrokerPort: TLabel
        Left = 12
        Top = 30
        Width = 36
        Height = 15
        Caption = 'Puerto:'
      end
      object edtBrokerPort: TEdit
        Left = 55
        Top = 26
        Width = 56
        Height = 23
        TabOrder = 0
        Text = '1883'
      end
      object btnBrokerStart: TButton
        Left = 121
        Top = 25
        Width = 110
        Height = 25
        Caption = '▶  Iniciar Broker'
        TabOrder = 1
        OnClick = btnBrokerStartClick
      end
      object btnBrokerStop: TButton
        Left = 237
        Top = 25
        Width = 90
        Height = 25
        Caption = '■  Detener'
        Enabled = False
        TabOrder = 2
        OnClick = btnBrokerStopClick
      end
      object btnClearBroker: TButton
        Left = 334
        Top = 25
        Width = 60
        Height = 25
        Caption = 'Limpiar'
        TabOrder = 3
        OnClick = btnClearBrokerClick
      end
      object lblBrokerStatus: TLabel
        Left = 12
        Top = 60
        Width = 200
        Height = 15
        Caption = 'Detenido'
        Font.Charset = DEFAULT_CHARSET
        Font.Color = clRed
        Font.Height = -12
        Font.Name = 'Segoe UI'
        Font.Style = [fsBold]
        ParentFont = False
      end
      object lblClients: TLabel
        Left = 230
        Top = 60
        Width = 220
        Height = 15
        Caption = 'Clientes conectados: 0'
        Font.Charset = DEFAULT_CHARSET
        Font.Color = clNavy
        Font.Height = -12
        Font.Name = 'Segoe UI'
        Font.Style = []
        ParentFont = False
      end
    end
    object grpBrokerLog: TGroupBox
      Left = 8
      Top = 116
      Width = 464
      Height = 556
      Anchors = [akLeft, akTop, akRight, akBottom]
      Caption = ' Log del Broker '
      TabOrder = 1
      object mBrokerLog: TMemo
        Left = 8
        Top = 20
        Width = 448
        Height = 528
        Anchors = [akLeft, akTop, akRight, akBottom]
        Font.Charset = DEFAULT_CHARSET
        Font.Color = clWindowText
        Font.Height = -11
        Font.Name = 'Consolas'
        Font.Style = []
        ParentFont = False
        ReadOnly = True
        ScrollBars = ssVertical
        TabOrder = 0
      end
    end
  end
  object splMain: TSplitter
    Left = 480
    Top = 0
    Height = 680
    Width = 8
    Cursor = crHSplit
    Align = alLeft
  end
  object pnlRight: TPanel
    Left = 488
    Top = 0
    Width = 552
    Height = 680
    Align = alClient
    BevelOuter = bvNone
    TabOrder = 1
    object grpConnect: TGroupBox
      Left = 8
      Top = 8
      Width = 536
      Height = 126
      Caption = ' Conexión '
      TabOrder = 0
      object lblHost: TLabel
        Left = 12
        Top = 30
        Width = 27
        Height = 15
        Caption = 'Host:'
      end
      object edtHost: TEdit
        Left = 45
        Top = 26
        Width = 180
        Height = 23
        TabOrder = 0
        Text = 'localhost'
      end
      object lblClientPort: TLabel
        Left = 235
        Top = 30
        Width = 36
        Height = 15
        Caption = 'Puerto:'
      end
      object edtClientPort: TEdit
        Left = 277
        Top = 26
        Width = 56
        Height = 23
        TabOrder = 1
        Text = '1883'
      end
      object lblClientID: TLabel
        Left = 12
        Top = 62
        Width = 45
        Height = 15
        Caption = 'ClientID:'
      end
      object edtClientID: TEdit
        Left = 63
        Top = 58
        Width = 270
        Height = 23
        TabOrder = 2
        Text = 'delphi-client-1'
      end
      object btnConnect: TButton
        Left = 12
        Top = 92
        Width = 110
        Height = 25
        Caption = '⚡  Conectar'
        TabOrder = 3
        OnClick = btnConnectClick
      end
      object btnDisconnect: TButton
        Left = 128
        Top = 92
        Width = 110
        Height = 25
        Caption = '✕  Desconectar'
        Enabled = False
        TabOrder = 4
        OnClick = btnDisconnectClick
      end
      object lblClientStatus: TLabel
        Left = 248
        Top = 96
        Width = 280
        Height = 15
        Caption = 'Desconectado'
        Font.Charset = DEFAULT_CHARSET
        Font.Color = clRed
        Font.Height = -12
        Font.Name = 'Segoe UI'
        Font.Style = [fsBold]
        ParentFont = False
      end
    end
    object grpSubscribe: TGroupBox
      Left = 8
      Top = 142
      Width = 536
      Height = 60
      Caption = ' Suscribir '
      TabOrder = 1
      object lblSubFilter: TLabel
        Left = 12
        Top = 24
        Width = 33
        Height = 15
        Caption = 'Filtro:'
      end
      object edtSubTopic: TEdit
        Left = 51
        Top = 20
        Width = 230
        Height = 23
        TabOrder = 0
        Text = '#'
      end
      object lblSubQoS: TLabel
        Left = 291
        Top = 24
        Width = 26
        Height = 15
        Caption = 'QoS:'
      end
      object cbSubQoS: TComboBox
        Left = 323
        Top = 20
        Width = 48
        Height = 23
        Style = csDropDownList
        ItemIndex = 0
        TabOrder = 1
        Text = '0'
        Items.Strings = (
          '0'
          '1'
          '2')
      end
      object btnSubscribe: TButton
        Left = 379
        Top = 19
        Width = 72
        Height = 25
        Caption = 'Suscribir'
        Enabled = False
        TabOrder = 2
        OnClick = btnSubscribeClick
      end
      object btnUnsubscribe: TButton
        Left = 457
        Top = 19
        Width = 72
        Height = 25
        Caption = 'Quitar'
        Enabled = False
        TabOrder = 3
        OnClick = btnUnsubscribeClick
      end
    end
    object grpPublish: TGroupBox
      Left = 8
      Top = 210
      Width = 536
      Height = 100
      Caption = ' Publicar '
      TabOrder = 2
      object lblPubTopic: TLabel
        Left = 12
        Top = 30
        Width = 36
        Height = 15
        Caption = 'Topic:'
      end
      object edtPubTopic: TEdit
        Left = 54
        Top = 26
        Width = 330
        Height = 23
        TabOrder = 0
        Text = 'sensor/sala/temperatura'
      end
      object lblPubPayload: TLabel
        Left = 12
        Top = 62
        Width = 49
        Height = 15
        Caption = 'Payload:'
      end
      object edtPubPayload: TEdit
        Left = 67
        Top = 58
        Width = 317
        Height = 23
        TabOrder = 1
        Text = '22.5'
      end
      object lblPubQoS: TLabel
        Left = 390
        Top = 30
        Width = 26
        Height = 15
        Caption = 'QoS:'
      end
      object cbPubQoS: TComboBox
        Left = 422
        Top = 26
        Width = 48
        Height = 23
        Style = csDropDownList
        ItemIndex = 0
        TabOrder = 2
        Text = '0'
        Items.Strings = (
          '0'
          '1'
          '2')
      end
      object chkRetain: TCheckBox
        Left = 390
        Top = 62
        Width = 80
        Height = 17
        Caption = 'Retain'
        TabOrder = 3
      end
      object btnPublish: TButton
        Left = 390
        Top = 57
        Width = 80
        Height = 25
        Caption = 'Publicar'
        Enabled = False
        TabOrder = 4
        OnClick = btnPublishClick
      end
    end
    object grpMessages: TGroupBox
      Left = 8
      Top = 318
      Width = 536
      Height = 354
      Anchors = [akLeft, akTop, akRight, akBottom]
      Caption = ' Mensajes recibidos '
      TabOrder = 3
      object mMessages: TMemo
        Left = 8
        Top = 20
        Width = 520
        Height = 296
        Anchors = [akLeft, akTop, akRight, akBottom]
        Font.Charset = DEFAULT_CHARSET
        Font.Color = clWindowText
        Font.Height = -11
        Font.Name = 'Consolas'
        Font.Style = []
        ParentFont = False
        ReadOnly = True
        ScrollBars = ssVertical
        TabOrder = 0
      end
      object btnClearClient: TButton
        Left = 8
        Top = 322
        Width = 75
        Height = 25
        Anchors = [akLeft, akBottom]
        Caption = 'Limpiar'
        TabOrder = 1
        OnClick = btnClearClientClick
      end
    end
  end
end
