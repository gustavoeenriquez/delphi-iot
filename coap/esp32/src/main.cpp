#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>

/*
  CoAP Server — ESP32 Wroom
  UDP port : 5683  (COAP_DEFAULT_PORT)
  WiFi     : set SSID / PASS below

  Resources:
    GET  /hello           → 2.05 "Hello from ESP32"
    GET  /sensors/temp    → 2.05 simulated temperature (JSON)
    GET  /sensors/light   → 2.05 simulated light level (JSON)
    PUT  /actuators/led   → 2.04  turns LED on/off ("1"/"0")
    GET  /actuators/led   → 2.05 current LED state

  CON requests receive a piggybacked ACK.
  NON requests receive a NON response.
  Unknown path → 4.04 Not Found.
  Wrong method → 4.05 Method Not Allowed.
*/

// ── WiFi credentials ─────────────────────────────────────────────────────────
#define WIFI_SSID  "YourSSID"
#define WIFI_PASS  "YourPassword"

// ── CoAP constants ────────────────────────────────────────────────────────────
#define COAP_PORT        5683
#define COAP_VERSION     1

// Message types
#define COAP_CON  0
#define COAP_NON  1
#define COAP_ACK  2
#define COAP_RST  3

// Codes
#define COAP_EMPTY          0x00
#define COAP_GET            0x01
#define COAP_POST           0x02
#define COAP_PUT            0x03
#define COAP_DELETE         0x04
#define COAP_CREATED        0x41
#define COAP_DELETED        0x42
#define COAP_CHANGED        0x44
#define COAP_CONTENT        0x45
#define COAP_BAD_REQUEST    0x80
#define COAP_NOT_FOUND      0x84
#define COAP_METHOD_NA      0x85
#define COAP_INTERNAL_ERR   0xA0

// Option numbers
#define OPT_URI_PATH        11
#define OPT_CONTENT_FORMAT  12
#define CF_TEXT_PLAIN       0
#define CF_APP_JSON         50

#ifndef LED_BUILTIN
#define LED_BUILTIN 2
#endif

// ── UDP ───────────────────────────────────────────────────────────────────────
WiFiUDP udp;

#define BUF_SIZE 512
uint8_t rxBuf[BUF_SIZE];
uint8_t txBuf[BUF_SIZE];

// ── State ─────────────────────────────────────────────────────────────────────
bool ledState = false;

// ── CoAP frame helpers ────────────────────────────────────────────────────────

// Read option delta/length extended value
// Returns the actual value and advances *pos.
static int readOptionExt(const uint8_t* pkt, int* pos, int pktLen, uint8_t nibble) {
  if (nibble <= 12) return nibble;
  if (nibble == 13) {
    if (*pos >= pktLen) return -1;
    int v = pkt[*pos] + 13; (*pos)++; return v;
  }
  if (nibble == 14) {
    if (*pos + 1 >= pktLen) return -1;
    int v = ((pkt[*pos] << 8) | pkt[*pos+1]) + 269; (*pos) += 2; return v;
  }
  return -1; // 15 reserved / payload marker
}

// Parse URI-Path from options into path[] (slash-separated, no leading slash).
// Returns false if parse fails.
static bool parseUriPath(const uint8_t* pkt, int pktLen,
                          int optStart,   // byte offset after token
                          char* path, int pathMax) {
  int pos   = optStart;
  int prev  = 0;
  int pLen  = 0;
  path[0]   = '\0';

  while (pos < pktLen) {
    uint8_t b = pkt[pos++];
    if (b == 0xFF) break;                // payload marker

    uint8_t dn = (b >> 4) & 0x0F;
    uint8_t ln = b & 0x0F;

    int delta = readOptionExt(pkt, &pos, pktLen, dn);
    int len   = readOptionExt(pkt, &pos, pktLen, ln);
    if (delta < 0 || len < 0) return false;

    int optNum = prev + delta;
    prev = optNum;

    if (optNum == OPT_URI_PATH && len > 0) {
      if (pLen > 0 && pLen < pathMax - 1) path[pLen++] = '/';
      int copy = (len < pathMax - pLen - 1) ? len : pathMax - pLen - 1;
      memcpy(path + pLen, pkt + pos, copy);
      pLen += copy;
      path[pLen] = '\0';
    }
    pos += len;
  }
  return true;
}

// Returns offset of payload (after 0xFF marker), or pktLen if none.
static int payloadStart(const uint8_t* pkt, int pktLen, int optStart) {
  int pos  = optStart;
  int prev = 0;
  while (pos < pktLen) {
    uint8_t b = pkt[pos];
    if (b == 0xFF) return pos + 1;
    uint8_t dn = (b >> 4) & 0x0F;
    uint8_t ln = b & 0x0F;
    pos++;
    int delta = readOptionExt(pkt, &pos, pktLen, dn);
    int len   = readOptionExt(pkt, &pos, pktLen, ln);
    if (delta < 0 || len < 0) return pktLen;
    prev += delta;
    pos += len;
  }
  return pktLen;
}

// Write a single-byte option (delta≤12, len≤12)
static int writeOptionTiny(uint8_t* buf, int pos, int delta, int optLen,
                             const uint8_t* val) {
  buf[pos++] = ((delta & 0x0F) << 4) | (optLen & 0x0F);
  memcpy(buf + pos, val, optLen);
  return pos + optLen;
}

// Write Content-Format option (number 12, 0–50 fits in 1 byte, delta from prevOpt)
static int writeContentFormat(uint8_t* buf, int pos, int prevOpt, int cf) {
  int delta = OPT_CONTENT_FORMAT - prevOpt;
  uint8_t cfByte = (uint8_t)cf;
  return writeOptionTiny(buf, pos, delta, 1, &cfByte);
}

// Build and send a CoAP response
static void sendResponse(const char* remoteIP, uint16_t remotePort,
                          uint8_t msgType, uint8_t code,
                          uint16_t msgID, const uint8_t* token, int tklLen,
                          int contentFormat,
                          const uint8_t* payload, int payLen) {
  int pos = 0;

  // Fixed header
  txBuf[pos++] = (COAP_VERSION << 6) | (msgType << 4) | (tklLen & 0x0F);
  txBuf[pos++] = code;
  txBuf[pos++] = (msgID >> 8) & 0xFF;
  txBuf[pos++] = msgID & 0xFF;

  // Token
  memcpy(txBuf + pos, token, tklLen);
  pos += tklLen;

  // Content-Format option (if applicable)
  if (contentFormat >= 0 && payLen > 0) {
    pos = writeContentFormat(txBuf, pos, 0, contentFormat);
  }

  // Payload
  if (payLen > 0) {
    txBuf[pos++] = 0xFF; // payload marker
    memcpy(txBuf + pos, payload, payLen);
    pos += payLen;
  }

  udp.beginPacket(remoteIP, remotePort);
  udp.write(txBuf, pos);
  udp.endPacket();
}

// ── Resource handlers ─────────────────────────────────────────────────────────

static void handleHello(uint8_t fc, uint8_t msgType, uint16_t msgID,
                          const uint8_t* token, int tkl,
                          const char* remIP, uint16_t remPort) {
  if (fc != COAP_GET) {
    sendResponse(remIP, remPort,
      (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
      COAP_METHOD_NA, msgID, token, tkl, -1, nullptr, 0);
    return;
  }
  const char* body = "Hello from ESP32";
  sendResponse(remIP, remPort,
    (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
    COAP_CONTENT, msgID, token, tkl,
    CF_TEXT_PLAIN, (const uint8_t*)body, strlen(body));
}

static void handleTemp(uint8_t fc, uint8_t msgType, uint16_t msgID,
                         const uint8_t* token, int tkl,
                         const char* remIP, uint16_t remPort) {
  if (fc != COAP_GET) {
    sendResponse(remIP, remPort,
      (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
      COAP_METHOD_NA, msgID, token, tkl, -1, nullptr, 0);
    return;
  }
  // Simulate temperature 20-30°C
  float t = 20.0f + (float)(millis() % 1000) / 100.0f;
  char body[40];
  snprintf(body, sizeof(body), "{\"temp\":%.1f}", t);
  sendResponse(remIP, remPort,
    (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
    COAP_CONTENT, msgID, token, tkl,
    CF_APP_JSON, (const uint8_t*)body, strlen(body));
}

static void handleLight(uint8_t fc, uint8_t msgType, uint16_t msgID,
                          const uint8_t* token, int tkl,
                          const char* remIP, uint16_t remPort) {
  if (fc != COAP_GET) {
    sendResponse(remIP, remPort,
      (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
      COAP_METHOD_NA, msgID, token, tkl, -1, nullptr, 0);
    return;
  }
  int lux = (int)(analogRead(34) * 100.0f / 4095.0f);
  char body[40];
  snprintf(body, sizeof(body), "{\"light\":%d}", lux);
  sendResponse(remIP, remPort,
    (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
    COAP_CONTENT, msgID, token, tkl,
    CF_APP_JSON, (const uint8_t*)body, strlen(body));
}

static void handleLed(uint8_t fc, uint8_t msgType, uint16_t msgID,
                        const uint8_t* token, int tkl,
                        const uint8_t* payload, int payLen,
                        const char* remIP, uint16_t remPort) {
  if (fc == COAP_GET) {
    char body[16];
    snprintf(body, sizeof(body), "%d", ledState ? 1 : 0);
    sendResponse(remIP, remPort,
      (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
      COAP_CONTENT, msgID, token, tkl,
      CF_TEXT_PLAIN, (const uint8_t*)body, strlen(body));
    return;
  }
  if (fc == COAP_PUT) {
    if (payLen > 0) {
      ledState = (payload[0] == '1');
      digitalWrite(LED_BUILTIN, ledState ? HIGH : LOW);
    }
    sendResponse(remIP, remPort,
      (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
      COAP_CHANGED, msgID, token, tkl, -1, nullptr, 0);
    return;
  }
  sendResponse(remIP, remPort,
    (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
    COAP_METHOD_NA, msgID, token, tkl, -1, nullptr, 0);
}

// ── Main dispatch ─────────────────────────────────────────────────────────────

static void processPacket(const uint8_t* pkt, int pktLen,
                            const char* remIP, uint16_t remPort) {
  if (pktLen < 4) return;

  uint8_t  ver     = (pkt[0] >> 6) & 0x03;
  uint8_t  msgType = (pkt[0] >> 4) & 0x03;
  uint8_t  tkl     = pkt[0] & 0x0F;
  uint8_t  code    = pkt[1];
  uint16_t msgID   = ((uint16_t)pkt[2] << 8) | pkt[3];

  if (ver != COAP_VERSION) return;
  if (4 + tkl > pktLen) return;

  const uint8_t* token   = pkt + 4;
  int            optStart = 4 + tkl;

  // Empty CON → RST
  if (code == COAP_EMPTY && msgType == COAP_CON) {
    uint8_t rst[4];
    rst[0] = (COAP_VERSION << 6) | (COAP_RST << 4) | 0;
    rst[1] = COAP_EMPTY;
    rst[2] = pkt[2]; rst[3] = pkt[3];
    udp.beginPacket(remIP, remPort);
    udp.write(rst, 4);
    udp.endPacket();
    return;
  }

  if (code == COAP_EMPTY) return; // NON empty — ignore

  // Parse path
  char path[64];
  if (!parseUriPath(pkt, pktLen, optStart, path, sizeof(path))) return;

  // Locate payload
  int    pStart = payloadStart(pkt, pktLen, optStart);
  const uint8_t* payload = pkt + pStart;
  int    payLen  = pktLen - pStart;

  // Dispatch
  if (strcmp(path, "hello") == 0) {
    handleHello(code, msgType, msgID, token, tkl, remIP, remPort);
  } else if (strcmp(path, "sensors/temp") == 0) {
    handleTemp(code, msgType, msgID, token, tkl, remIP, remPort);
  } else if (strcmp(path, "sensors/light") == 0) {
    handleLight(code, msgType, msgID, token, tkl, remIP, remPort);
  } else if (strcmp(path, "actuators/led") == 0) {
    handleLed(code, msgType, msgID, token, tkl,
               payload, payLen, remIP, remPort);
  } else {
    sendResponse(remIP, remPort,
      (msgType == COAP_CON) ? COAP_ACK : COAP_NON,
      COAP_NOT_FOUND, msgID, token, tkl, -1, nullptr, 0);
  }
}

// ── Setup / loop ──────────────────────────────────────────────────────────────

void setup() {
  Serial.begin(115200);
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);

  WiFi.begin(WIFI_SSID, WIFI_PASS);
  Serial.print("Connecting to WiFi");
  while (WiFi.status() != WL_CONNECTED) {
    delay(500);
    Serial.print('.');
  }
  Serial.println();
  Serial.print("IP: ");
  Serial.println(WiFi.localIP());

  udp.begin(COAP_PORT);
  Serial.print("CoAP listening on UDP port ");
  Serial.println(COAP_PORT);
}

void loop() {
  int pktLen = udp.parsePacket();
  if (pktLen > 0) {
    if (pktLen > BUF_SIZE) pktLen = BUF_SIZE;
    udp.read(rxBuf, pktLen);
    processPacket(rxBuf, pktLen,
                   udp.remoteIP().toString().c_str(),
                   udp.remotePort());
    digitalWrite(LED_BUILTIN, HIGH);
    delay(5);
    digitalWrite(LED_BUILTIN, LOW);
  }
}
