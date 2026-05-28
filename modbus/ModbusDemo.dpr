program ModbusDemo;

{$APPTYPE CONSOLE}

{$R *.res}

uses
  System.SysUtils,
  System.Classes,
  Modbus.Types    in 'Modbus.Types.pas',
  Modbus.Codec    in 'Modbus.Codec.pas',
  Modbus.TCP.Master in 'Modbus.TCP.Master.pas',
  Modbus.TCP.Slave  in 'Modbus.TCP.Slave.pas';

// ── Loopback test: Slave + Master on the same machine ────────────────────────

procedure RunLoopbackTest;
var
  Slave:     TModbusTCPSlave;
  Master:    TModbusTCPMaster;
  Regs:      TModbusRegisters;
  Coils:     TModbusCoils;
  I:         Integer;
  LPass:     Integer;
  LFail:     Integer;

  procedure Check(const ALabel: string; AResult, AExpected: Boolean); overload;
  begin
    if AResult = AExpected then
    begin
      Writeln('  [PASS] ', ALabel);
      Inc(LPass);
    end else
    begin
      Writeln('  [FAIL] ', ALabel, ' — got ', AResult, ' expected ', AExpected);
      Inc(LFail);
    end;
  end;

  procedure CheckW(const ALabel: string; AResult, AExpected: Word); overload;
  begin
    if AResult = AExpected then
    begin
      Writeln('  [PASS] ', ALabel);
      Inc(LPass);
    end else
    begin
      Writeln('  [FAIL] ', ALabel, ' — got ', AResult, ' expected ', AExpected);
      Inc(LFail);
    end;
  end;

begin
  LPass := 0;
  LFail := 0;
  Slave  := TModbusTCPSlave.Create;
  Master := TModbusTCPMaster.Create;
  try
    // Start slave on port 15020 (unprivileged)
    Slave.Start(15020);
    Writeln('Slave listening on port 15020');

    Master.Connect('127.0.0.1', 15020);
    Writeln('Master connected');

    // ── Holding registers ────────────────────────────────────────────────
    Writeln;
    Writeln('--- Holding Registers ---');

    // Pre-seed via data model
    Slave.SetHoldingRegister(0, 1000);
    Slave.SetHoldingRegister(1, 2000);
    Slave.SetHoldingRegister(2, 3000);

    Regs := Master.ReadHoldingRegisters(1, 0, 3);
    CheckW('ReadHoldingRegisters[0] = 1000', Regs[0], 1000);
    CheckW('ReadHoldingRegisters[1] = 2000', Regs[1], 2000);
    CheckW('ReadHoldingRegisters[2] = 3000', Regs[2], 3000);

    Master.WriteSingleRegister(1, 5, $ABCD);
    CheckW('WriteSingleRegister[5] = $ABCD',
            Master.ReadHoldingRegisters(1, 5, 1)[0], $ABCD);

    SetLength(Regs, 4);
    Regs[0] := 10; Regs[1] := 20; Regs[2] := 30; Regs[3] := 40;
    Master.WriteMultipleRegisters(1, 10, Regs);
    Regs := Master.ReadHoldingRegisters(1, 10, 4);
    CheckW('WriteMultipleRegisters[10] = 10', Regs[0], 10);
    CheckW('WriteMultipleRegisters[11] = 20', Regs[1], 20);
    CheckW('WriteMultipleRegisters[12] = 30', Regs[2], 30);
    CheckW('WriteMultipleRegisters[13] = 40', Regs[3], 40);

    // ── Input registers (read-only) ──────────────────────────────────────
    Writeln;
    Writeln('--- Input Registers ---');
    Slave.SetInputRegister(0, $BEEF);
    Regs := Master.ReadInputRegisters(1, 0, 1);
    CheckW('ReadInputRegisters[0] = $BEEF', Regs[0], $BEEF);

    // ── Coils ────────────────────────────────────────────────────────────
    Writeln;
    Writeln('--- Coils ---');
    Slave.SetCoil(0, True);
    Slave.SetCoil(1, False);
    Slave.SetCoil(2, True);
    Coils := Master.ReadCoils(1, 0, 3);
    Check('ReadCoils[0] = True',  Coils[0], True);
    Check('ReadCoils[1] = False', Coils[1], False);
    Check('ReadCoils[2] = True',  Coils[2], True);

    Master.WriteSingleCoil(1, 7, True);
    Coils := Master.ReadCoils(1, 7, 1);
    Check('WriteSingleCoil[7] = True', Coils[0], True);

    // WriteMultipleCoils: 8 alternating bits
    SetLength(Coils, 8);
    for I := 0 to 7 do Coils[I] := Odd(I);
    Master.WriteMultipleCoils(1, 20, Coils);
    Coils := Master.ReadCoils(1, 20, 8);
    for I := 0 to 7 do
      Check(Format('WriteMultipleCoils[%d] = %s', [20+I, BoolToStr(Odd(I), True)]),
            Coils[I], Odd(I));

    // ── Discrete inputs (read-only) ──────────────────────────────────────
    Writeln;
    Writeln('--- Discrete Inputs ---');
    Slave.SetDiscreteInput(0, True);
    Slave.SetDiscreteInput(1, True);
    Slave.SetDiscreteInput(2, False);
    Coils := Master.ReadDiscreteInputs(1, 0, 3);
    Check('ReadDiscreteInputs[0] = True',  Coils[0], True);
    Check('ReadDiscreteInputs[1] = True',  Coils[1], True);
    Check('ReadDiscreteInputs[2] = False', Coils[2], False);

    // ── Exception response ───────────────────────────────────────────────
    Writeln;
    Writeln('--- Exception handling ---');
    try
      Master.ReadHoldingRegisters(1, 60000, 10000); // out of range
      Writeln('  [FAIL] Expected EModbusException');
      Inc(LFail);
    except
      on E: EModbusException do
      begin
        Writeln('  [PASS] Exception 02 (Illegal Data Address): ', E.Message);
        Inc(LPass);
      end;
    end;

    Writeln;
    Writeln(Format('Results: %d passed, %d failed', [LPass, LFail]));

  finally
    Master.Disconnect;
    Master.Free;
    Slave.Stop;
    Slave.Free;
  end;
end;

// ── CRC16 self-test ──────────────────────────────────────────────────────────

procedure RunCRCTest;
var
  LData: TBytes;
  LCRC:  Word;
begin
  Writeln('--- CRC16 self-test ---');
  // [01 03 00 00 00 0A] → RTU bytes: ... C5 CD  (lo=$C5, hi=$CD → word $CDC5)
  LData := TBytes.Create($01, $03, $00, $00, $00, $0A);
  LCRC  := TModbusCodec.CRC16(LData);
  if LCRC = $CDC5 then
    Writeln('  [PASS] CRC16([01 03 00 00 00 0A]) = CDC5')
  else
    Writeln(Format('  [FAIL] CRC16 expected CDC5 got %04X', [LCRC]));

  // [01 04 00 01 00 02] → RTU bytes: ... 20 0B  (lo=$20, hi=$0B → word $0B20)
  LData := TBytes.Create($01, $04, $00, $01, $00, $02);
  LCRC  := TModbusCodec.CRC16(LData);
  if LCRC = $0B20 then
    Writeln('  [PASS] CRC16([01 04 00 01 00 02]) = 0B20')
  else
    Writeln(Format('  [FAIL] CRC16 expected 0B20 got %04X', [LCRC]));
end;

begin
  try
    Writeln('=== Modbus TCP/RTU Library Demo ===');
    Writeln;
    RunCRCTest;
    Writeln;
    RunLoopbackTest;
  except
    on E: Exception do
    begin
      Writeln('ERROR: ', E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
  Writeln;
  Write('Press Enter to exit...');
  Readln;
end.
