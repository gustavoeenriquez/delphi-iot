#include <Arduino.h>

/*
  Modbus RTU Slave — ESP32 Wroom
  Unit ID : 1
  Baud    : 9600, 8N1
  Port    : USB-Serial (Serial0 → CH340 → COM5 on PC)

  Data model:
    Coils [0..15]            — R/W booleans
    Discrete Inputs [0..15]  — R-only booleans (pre-seeded with alternating values)
    Holding Regs [0..15]     — R/W words
    Input Regs [0..15]       — R-only words (pre-seeded: reg[i] = (i+1)*100)

  FC01 Read Coils
  FC02 Read Discrete Inputs
  FC03 Read Holding Registers
  FC04 Read Input Registers
  FC05 Write Single Coil
  FC06 Write Single Register
  FC0F Write Multiple Coils
  FC10 Write Multiple Registers
*/

#define UNIT_ID    1
#define BAUD_RATE  9600
#define TABLE_SIZE 16

#ifndef LED_BUILTIN
#define LED_BUILTIN 2
#endif

// ── Data model ────────────────────────────────────────────────────────────────
bool     coils[TABLE_SIZE];
bool     discreteInputs[TABLE_SIZE];
uint16_t holdingRegs[TABLE_SIZE];
uint16_t inputRegs[TABLE_SIZE];

// ── CRC16 (Modbus, poly 0xA001) ───────────────────────────────────────────────
uint16_t crc16(const uint8_t* data, int len) {
  uint16_t crc = 0xFFFF;
  for (int i = 0; i < len; i++) {
    crc ^= data[i];
    for (int b = 0; b < 8; b++) {
      if (crc & 0x0001) crc = (crc >> 1) ^ 0xA001;
      else              crc >>= 1;
    }
  }
  return crc;
}

// ── Frame buffer ──────────────────────────────────────────────────────────────
#define BUF_SIZE 256
uint8_t  rxBuf[BUF_SIZE];
int      rxLen = 0;
uint32_t lastByteTime = 0;
#define FRAME_TIMEOUT_MS 5  // 3.5 char times @ 9600 ≈ 4 ms

// ── Send response ─────────────────────────────────────────────────────────────
void sendResponse(uint8_t* pdu, int pduLen) {
  uint8_t frame[BUF_SIZE];
  frame[0] = UNIT_ID;
  memcpy(&frame[1], pdu, pduLen);
  uint16_t crc = crc16(frame, 1 + pduLen);
  frame[1 + pduLen]     = crc & 0xFF;        // CRC low byte first
  frame[1 + pduLen + 1] = (crc >> 8) & 0xFF;
  Serial.write(frame, 1 + pduLen + 2);
}

void sendException(uint8_t fc, uint8_t exCode) {
  uint8_t pdu[2] = { (uint8_t)(fc | 0x80), exCode };
  sendResponse(pdu, 2);
}

// ── Process one request frame ─────────────────────────────────────────────────
void processFrame(uint8_t* frame, int len) {
  // Minimum: UnitID(1) + FC(1) + 4 data + CRC(2) = 8 bytes
  if (len < 4) return;

  // Check unit ID
  if (frame[0] != UNIT_ID) return;  // not for us

  // Verify CRC
  uint16_t crcCalc = crc16(frame, len - 2);
  uint16_t crcRecv = frame[len-2] | ((uint16_t)frame[len-1] << 8);
  if (crcCalc != crcRecv) return;  // silently discard bad CRC

  uint8_t* pdu    = &frame[1];
  int      pduLen = len - 3;  // minus UnitID and CRC
  uint8_t  fc     = pdu[0];

  if (pduLen < 1) { sendException(fc, 0x03); return; }

  uint16_t addr, count, value;
  uint8_t  byteCount;
  uint8_t  resp[BUF_SIZE];
  int      respLen = 0;

  switch (fc) {

    // FC01 Read Coils
    case 0x01:
      if (pduLen < 5) { sendException(fc, 0x03); return; }
      addr  = ((uint16_t)pdu[1] << 8) | pdu[2];
      count = ((uint16_t)pdu[3] << 8) | pdu[4];
      if (addr + count > TABLE_SIZE) { sendException(fc, 0x02); return; }
      byteCount = (count + 7) / 8;
      resp[respLen++] = fc;
      resp[respLen++] = byteCount;
      memset(&resp[respLen], 0, byteCount);
      for (int i = 0; i < count; i++)
        if (coils[addr + i]) resp[respLen + i/8] |= (1 << (i % 8));
      respLen += byteCount;
      sendResponse(resp, respLen);
      break;

    // FC02 Read Discrete Inputs
    case 0x02:
      if (pduLen < 5) { sendException(fc, 0x03); return; }
      addr  = ((uint16_t)pdu[1] << 8) | pdu[2];
      count = ((uint16_t)pdu[3] << 8) | pdu[4];
      if (addr + count > TABLE_SIZE) { sendException(fc, 0x02); return; }
      byteCount = (count + 7) / 8;
      resp[respLen++] = fc;
      resp[respLen++] = byteCount;
      memset(&resp[respLen], 0, byteCount);
      for (int i = 0; i < count; i++)
        if (discreteInputs[addr + i]) resp[respLen + i/8] |= (1 << (i % 8));
      respLen += byteCount;
      sendResponse(resp, respLen);
      break;

    // FC03 Read Holding Registers
    case 0x03:
      if (pduLen < 5) { sendException(fc, 0x03); return; }
      addr  = ((uint16_t)pdu[1] << 8) | pdu[2];
      count = ((uint16_t)pdu[3] << 8) | pdu[4];
      if (addr + count > TABLE_SIZE) { sendException(fc, 0x02); return; }
      resp[respLen++] = fc;
      resp[respLen++] = count * 2;
      for (int i = 0; i < count; i++) {
        resp[respLen++] = holdingRegs[addr + i] >> 8;
        resp[respLen++] = holdingRegs[addr + i] & 0xFF;
      }
      sendResponse(resp, respLen);
      break;

    // FC04 Read Input Registers
    case 0x04:
      if (pduLen < 5) { sendException(fc, 0x03); return; }
      addr  = ((uint16_t)pdu[1] << 8) | pdu[2];
      count = ((uint16_t)pdu[3] << 8) | pdu[4];
      if (addr + count > TABLE_SIZE) { sendException(fc, 0x02); return; }
      resp[respLen++] = fc;
      resp[respLen++] = count * 2;
      for (int i = 0; i < count; i++) {
        resp[respLen++] = inputRegs[addr + i] >> 8;
        resp[respLen++] = inputRegs[addr + i] & 0xFF;
      }
      sendResponse(resp, respLen);
      break;

    // FC05 Write Single Coil
    case 0x05:
      if (pduLen < 5) { sendException(fc, 0x03); return; }
      addr  = ((uint16_t)pdu[1] << 8) | pdu[2];
      value = ((uint16_t)pdu[3] << 8) | pdu[4];
      if (addr >= TABLE_SIZE) { sendException(fc, 0x02); return; }
      if (value != 0xFF00 && value != 0x0000) { sendException(fc, 0x03); return; }
      coils[addr] = (value == 0xFF00);
      // Echo request
      resp[0] = fc; resp[1] = pdu[1]; resp[2] = pdu[2];
      resp[3] = pdu[3]; resp[4] = pdu[4];
      sendResponse(resp, 5);
      break;

    // FC06 Write Single Register
    case 0x06:
      if (pduLen < 5) { sendException(fc, 0x03); return; }
      addr  = ((uint16_t)pdu[1] << 8) | pdu[2];
      value = ((uint16_t)pdu[3] << 8) | pdu[4];
      if (addr >= TABLE_SIZE) { sendException(fc, 0x02); return; }
      holdingRegs[addr] = value;
      resp[0] = fc; resp[1] = pdu[1]; resp[2] = pdu[2];
      resp[3] = pdu[3]; resp[4] = pdu[4];
      sendResponse(resp, 5);
      break;

    // FC0F Write Multiple Coils
    case 0x0F:
      if (pduLen < 6) { sendException(fc, 0x03); return; }
      addr      = ((uint16_t)pdu[1] << 8) | pdu[2];
      count     = ((uint16_t)pdu[3] << 8) | pdu[4];
      byteCount = pdu[5];
      if (addr + count > TABLE_SIZE) { sendException(fc, 0x02); return; }
      for (int i = 0; i < count; i++)
        coils[addr + i] = (pdu[6 + i/8] >> (i % 8)) & 0x01;
      resp[0] = fc; resp[1] = pdu[1]; resp[2] = pdu[2];
      resp[3] = pdu[3]; resp[4] = pdu[4];
      sendResponse(resp, 5);
      break;

    // FC10 Write Multiple Registers
    case 0x10:
      if (pduLen < 6) { sendException(fc, 0x03); return; }
      addr      = ((uint16_t)pdu[1] << 8) | pdu[2];
      count     = ((uint16_t)pdu[3] << 8) | pdu[4];
      byteCount = pdu[5];
      if (addr + count > TABLE_SIZE) { sendException(fc, 0x02); return; }
      for (int i = 0; i < count; i++)
        holdingRegs[addr + i] = ((uint16_t)pdu[6 + i*2] << 8) | pdu[7 + i*2];
      resp[0] = fc; resp[1] = pdu[1]; resp[2] = pdu[2];
      resp[3] = pdu[3]; resp[4] = pdu[4];
      sendResponse(resp, 5);
      break;

    default:
      sendException(fc, 0x01);  // Illegal Function
      break;
  }
}

// ── Setup ─────────────────────────────────────────────────────────────────────
void setup() {
  Serial.begin(BAUD_RATE);

  // Pre-seed data model with known values for testing
  for (int i = 0; i < TABLE_SIZE; i++) {
    coils[i]          = (i % 2 == 0);       // alternating T/F
    discreteInputs[i] = (i % 3 == 0);       // every 3rd
    holdingRegs[i]    = (i + 1) * 100;      // 100, 200, 300, ...
    inputRegs[i]      = (i + 1) * 1000;     // 1000, 2000, 3000, ...
  }

  // LED as activity indicator
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);
}

// ── Loop ──────────────────────────────────────────────────────────────────────
void loop() {
  while (Serial.available()) {
    rxBuf[rxLen++] = Serial.read();
    lastByteTime   = millis();
    if (rxLen >= BUF_SIZE) rxLen = 0;  // overflow guard
  }

  // Process frame after inter-frame silence
  if (rxLen > 0 && (millis() - lastByteTime) >= FRAME_TIMEOUT_MS) {
    digitalWrite(LED_BUILTIN, HIGH);
    processFrame(rxBuf, rxLen);
    rxLen = 0;
    digitalWrite(LED_BUILTIN, LOW);
  }
}
