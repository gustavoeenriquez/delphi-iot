program ModbusRTUTest;

{$APPTYPE CONSOLE}
{$R *.res}

uses
  System.SysUtils,
  Modbus.Types    in 'Modbus.Types.pas',
  Modbus.Codec    in 'Modbus.Codec.pas',
  Modbus.RTU.Master in 'Modbus.RTU.Master.pas';

procedure RunTest(const APort: string);
const
  UNIT_ID: Byte = 1;
var
  M:      TModbusRTUMaster;
  Regs:   TModbusRegisters;
  Coils:  TModbusCoils;
  I:      Integer;
  LPass:  Integer;
  LFail:  Integer;

  procedure Chk(const ALabel: string; AGot, AExp: Boolean); overload;
  begin
    if AGot = AExp then begin Writeln('  [PASS] ', ALabel); Inc(LPass) end
    else begin Writeln(Format('  [FAIL] %s  got=%s  exp=%s', [ALabel, BoolToStr(AGot,True), BoolToStr(AExp,True)])); Inc(LFail) end;
  end;

  procedure ChkW(const ALabel: string; AGot, AExp: Word); overload;
  begin
    if AGot = AExp then begin Writeln('  [PASS] ', ALabel); Inc(LPass) end
    else begin Writeln(Format('  [FAIL] %s  got=%d  exp=%d', [ALabel, AGot, AExp])); Inc(LFail) end;
  end;

begin
  LPass := 0; LFail := 0;
  M := TModbusRTUMaster.Create;
  try
    M.Open(APort, 9600);
    Writeln('Port ', APort, ' opened at 9600 baud');
    Writeln;

    // ── FC03 Read Holding Registers (write-then-read to be idempotent) ───
    Writeln('--- FC03 Read Holding Registers ---');
    SetLength(Regs, 5);
    for I := 0 to 4 do Regs[I] := (I + 1) * 100;
    M.WriteMultipleRegisters(UNIT_ID, 0, Regs);
    Regs := M.ReadHoldingRegisters(UNIT_ID, 0, 5);
    for I := 0 to 4 do
      ChkW(Format('HoldReg[%d] = %d', [I, (I+1)*100]), Regs[I], (I+1)*100);

    // ── FC04 Read Input Registers ────────────────────────────────────────
    // ESP32 seeds: inputRegs[i] = (i+1)*1000
    Writeln;
    Writeln('--- FC04 Read Input Registers ---');
    Regs := M.ReadInputRegisters(UNIT_ID, 0, 4);
    for I := 0 to 3 do
      ChkW(Format('InputReg[%d] = %d', [I, (I+1)*1000]), Regs[I], (I+1)*1000);

    // ── FC06 Write Single Register ───────────────────────────────────────
    Writeln;
    Writeln('--- FC06 Write Single Register ---');
    M.WriteSingleRegister(UNIT_ID, 0, $1234);
    Regs := M.ReadHoldingRegisters(UNIT_ID, 0, 1);
    ChkW('WriteSingleReg[0] = $1234', Regs[0], $1234);

    M.WriteSingleRegister(UNIT_ID, 7, 9999);
    Regs := M.ReadHoldingRegisters(UNIT_ID, 7, 1);
    ChkW('WriteSingleReg[7] = 9999', Regs[0], 9999);

    // ── FC10 Write Multiple Registers ────────────────────────────────────
    Writeln;
    Writeln('--- FC10 Write Multiple Registers ---');
    SetLength(Regs, 4);
    Regs[0] := 10; Regs[1] := 20; Regs[2] := 30; Regs[3] := 40;
    M.WriteMultipleRegisters(UNIT_ID, 8, Regs);
    Regs := M.ReadHoldingRegisters(UNIT_ID, 8, 4);
    ChkW('MultiReg[8]=10', Regs[0], 10);
    ChkW('MultiReg[9]=20', Regs[1], 20);
    ChkW('MultiReg[10]=30', Regs[2], 30);
    ChkW('MultiReg[11]=40', Regs[3], 40);

    // ── FC01 Read Coils (write-then-read) ────────────────────────────────
    Writeln;
    Writeln('--- FC01 Read Coils ---');
    SetLength(Coils, 6);
    for I := 0 to 5 do Coils[I] := (I mod 2 = 0); // T F T F T F
    M.WriteMultipleCoils(UNIT_ID, 0, Coils);
    Coils := M.ReadCoils(UNIT_ID, 0, 6);
    for I := 0 to 5 do
      Chk(Format('Coil[%d] = %s', [I, BoolToStr((I mod 2=0),True)]), Coils[I], I mod 2 = 0);

    // ── FC05 Write Single Coil ───────────────────────────────────────────
    Writeln;
    Writeln('--- FC05 Write Single Coil ---');
    M.WriteSingleCoil(UNIT_ID, 1, True);
    Coils := M.ReadCoils(UNIT_ID, 1, 1);
    Chk('WriteCoil[1] = True', Coils[0], True);

    M.WriteSingleCoil(UNIT_ID, 0, False);
    Coils := M.ReadCoils(UNIT_ID, 0, 1);
    Chk('WriteCoil[0] = False', Coils[0], False);

    // ── FC0F Write Multiple Coils ────────────────────────────────────────
    Writeln;
    Writeln('--- FC0F Write Multiple Coils ---');
    SetLength(Coils, 8);
    for I := 0 to 7 do Coils[I] := Odd(I);
    M.WriteMultipleCoils(UNIT_ID, 4, Coils);
    Coils := M.ReadCoils(UNIT_ID, 4, 8);
    for I := 0 to 7 do
      Chk(Format('MultiCoil[%d]=%s', [4+I, BoolToStr(Odd(I),True)]), Coils[I], Odd(I));

    // ── FC02 Read Discrete Inputs ────────────────────────────────────────
    // ESP32 seeds: discreteInputs[i] = (i mod 3 = 0)  → T F F T F F ...
    Writeln;
    Writeln('--- FC02 Read Discrete Inputs ---');
    Coils := M.ReadDiscreteInputs(UNIT_ID, 0, 6);
    for I := 0 to 5 do
      Chk(Format('DiscInput[%d] = %s', [I, BoolToStr((I mod 3=0),True)]), Coils[I], I mod 3 = 0);

    // ── Exception: address out of range ──────────────────────────────────
    Writeln;
    Writeln('--- Exception handling ---');
    try
      M.ReadHoldingRegisters(UNIT_ID, 100, 10);  // > TABLE_SIZE=16
      Writeln('  [FAIL] Expected EModbusException'); Inc(LFail);
    except
      on E: EModbusException do begin
        Writeln('  [PASS] Exception 02 out-of-range: ', E.Message); Inc(LPass);
      end;
    end;

    Writeln;
    Writeln(Format('Results: %d passed, %d failed', [LPass, LFail]));
  finally
    M.Close;
    M.Free;
  end;
end;

var
  LPort: string;
begin
  try
    if ParamCount > 0 then
      LPort := ParamStr(1)
    else
      LPort := 'COM5';

    Writeln('=== Modbus RTU Test — ESP32 Slave ===');
    Writeln('Port: ', LPort);
    Writeln;
    RunTest(LPort);
  except
    on E: Exception do
    begin
      Writeln('ERROR: ', E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
  if DebugHook <> 0 then
  begin
    Write('Press Enter...'); Readln;
  end;
end.
