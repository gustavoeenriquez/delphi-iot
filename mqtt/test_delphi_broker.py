#!/usr/bin/env python3
"""
Cliente Python (paho-mqtt 2.x) para probar el broker MQTT Delphi.
Uso: python test_delphi_broker.py [host] [port]
"""

import sys
import time
import threading
import paho.mqtt.client as mqtt

HOST = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 1883

received_messages = []
connected_event   = threading.Event()
subscribed_event  = threading.Event()
publish_acks      = {}


def separator(title):
    print(f"\n{'-'*55}")
    print(f"  {title}")
    print(f"{'-'*55}")

def wait_for(ev, timeout=5.0, label=""):
    if not ev.wait(timeout):
        print(f"  [TIMEOUT] esperando {label}")
        return False
    return True

def make_client(cid):
    return mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id=cid,
        protocol=mqtt.MQTTv311,
        clean_session=True,
    )

# ---------------------------------------------------------------------------
# Callbacks cliente principal (VERSION2 API)
# ---------------------------------------------------------------------------
def on_connect(client, userdata, connect_flags, reason_code, properties):
    if reason_code.is_failure:
        print(f"[CONNECT] Rechazado: {reason_code}")
    else:
        print(f"[CONNECT] Conectado OK (reason={reason_code})")
        connected_event.set()

def on_disconnect(client, userdata, disconnect_flags, reason_code, properties):
    print(f"[DISCONNECT] reason={reason_code}")

def on_subscribe(client, userdata, mid, reason_codes, properties):
    qos_vals = [str(rc) for rc in reason_codes]
    print(f"[SUBACK]  mid={mid}  QoS={qos_vals}")
    subscribed_event.set()

def on_message(client, userdata, msg):
    payload = msg.payload.decode("utf-8", errors="replace")
    tag = "[RETAINED]" if msg.retain else "[MESSAGE] "
    print(f"  {tag} {msg.topic}  QoS={msg.qos}  payload={payload!r}")
    received_messages.append((msg.topic, msg.qos, msg.retain, payload))

def on_publish(client, userdata, mid, reason_code, properties):
    publish_acks[mid] = True


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
def run_tests():
    client = make_client("py-test-main")
    client.on_connect    = on_connect
    client.on_disconnect = on_disconnect
    client.on_subscribe  = on_subscribe
    client.on_message    = on_message
    client.on_publish    = on_publish
    client.will_set("py/status", "offline", qos=1, retain=True)

    print(f"\nConectando a {HOST}:{PORT} ...")
    try:
        client.connect(HOST, PORT, keepalive=10)
    except Exception as e:
        print(f"[ERROR] No se pudo conectar: {e}")
        return

    client.loop_start()
    if not wait_for(connected_event, 5, "CONNACK"):
        client.loop_stop()
        return

    # ------------------------------------------------------------------
    separator("TEST 1 -- Subscribe + Publish QoS 0")
    subscribed_event.clear(); received_messages.clear()
    client.subscribe("test/qos0", qos=0)
    wait_for(subscribed_event, 3, "SUBACK QoS0")
    client.publish("test/qos0", "hola QoS 0 desde Python", qos=0)
    time.sleep(0.8)
    ok = any(t == "test/qos0" for t, *_ in received_messages)
    print(f"  Resultado: {'PASS' if ok else 'FAIL'}  (mensajes recibidos: {len(received_messages)})")

    # ------------------------------------------------------------------
    separator("TEST 2 -- Subscribe + Publish QoS 1")
    subscribed_event.clear(); received_messages.clear()
    client.subscribe("test/qos1", qos=1)
    wait_for(subscribed_event, 3, "SUBACK QoS1")
    info = client.publish("test/qos1", "hola QoS 1 desde Python", qos=1)
    deadline = time.time() + 3
    while info.mid not in publish_acks and time.time() < deadline:
        time.sleep(0.1)
    time.sleep(0.8)
    ok = any(t == "test/qos1" for t, *_ in received_messages)
    print(f"  PUBACK recibido:   {'PASS' if info.mid in publish_acks else 'FAIL'}")
    print(f"  Mensaje entregado: {'PASS' if ok else 'FAIL'}")

    # ------------------------------------------------------------------
    separator("TEST 3 -- Subscribe + Publish QoS 2")
    subscribed_event.clear(); received_messages.clear()
    client.subscribe("test/qos2", qos=2)
    wait_for(subscribed_event, 3, "SUBACK QoS2")
    info = client.publish("test/qos2", "hola QoS 2 desde Python", qos=2)
    deadline = time.time() + 5
    while info.mid not in publish_acks and time.time() < deadline:
        time.sleep(0.1)
    time.sleep(0.8)
    ok = any(t == "test/qos2" for t, *_ in received_messages)
    print(f"  PUBCOMP recibido:  {'PASS' if info.mid in publish_acks else 'FAIL'}")
    print(f"  Mensaje entregado: {'PASS' if ok else 'FAIL'}")

    # ------------------------------------------------------------------
    separator("TEST 4 -- Wildcards (+ y #)")
    subscribed_event.clear(); received_messages.clear()
    client.subscribe([("sensor/+/temp", 0), ("home/#", 0)])
    wait_for(subscribed_event, 3, "SUBACK wildcards")
    client.publish("sensor/sala/temp",   "22.5",    qos=0)
    client.publish("sensor/cocina/temp", "18.0",    qos=0)
    client.publish("home/sala/luz",      "on",      qos=0)
    client.publish("home/cocina/luz",    "off",     qos=0)
    client.publish("home/garaje/puerta", "abierta", qos=0)
    time.sleep(1.0)
    count = len(received_messages)
    print(f"  Mensajes recibidos: {count} (esperado >=5)")
    for t, q, r, p in received_messages:
        print(f"    {t} = {p!r}")
    print(f"  Resultado: {'PASS' if count >= 5 else 'FAIL'}")

    # ------------------------------------------------------------------
    separator("TEST 5 -- Retained messages")
    client.publish("retained/test", "valor-retenido-py", qos=0, retain=True)
    time.sleep(0.5)

    retained_received = threading.Event()

    def on_c2_connect(c, ud, cf, rc, props):
        if not rc.is_failure:
            c.subscribe("retained/#", qos=0)

    def on_c2_msg(c, ud, msg):
        p = msg.payload.decode()
        print(f"  [RETAINED] {msg.topic} = {p!r}  retain={msg.retain}")
        retained_received.set()

    c2 = make_client("py-test-retained")
    c2.on_connect = on_c2_connect
    c2.on_message = on_c2_msg
    c2.connect(HOST, PORT)
    c2.loop_start()
    ok = retained_received.wait(4)
    c2.disconnect(); c2.loop_stop()
    print(f"  Resultado: {'PASS' if ok else 'FAIL'}")

    # ------------------------------------------------------------------
    separator("TEST 6 -- Last Will (LWT)")
    lwt_received = threading.Event()

    def on_watcher_connect(c, ud, cf, rc, props):
        if not rc.is_failure:
            c.subscribe("py/lwt", qos=0)

    def on_watcher_msg(c, ud, msg):
        p = msg.payload.decode()
        print(f"  [LWT] {msg.topic} = {p!r}")
        lwt_received.set()

    watcher = make_client("py-watcher")
    watcher.on_connect = on_watcher_connect
    watcher.on_message = on_watcher_msg
    watcher.connect(HOST, PORT)
    watcher.loop_start()
    time.sleep(1)

    dying = make_client("py-dying")
    dying.will_set("py/lwt", "py-dying cayo", qos=0, retain=False)
    dying.connect(HOST, PORT)
    dying.loop_start()
    time.sleep(0.5)
    dying.socket().close()   # cierre abrupto
    dying.loop_stop()

    ok = lwt_received.wait(8)
    watcher.disconnect(); watcher.loop_stop()
    print(f"  Resultado: {'PASS' if ok else 'FAIL'}")

    # ------------------------------------------------------------------
    separator("TEST 7 -- Keep-alive / PINGREQ")
    print("  keepalive=10s, esperando 25s (el cliente enviara PINGREQs) ...")
    start = time.time()
    time.sleep(25)
    still_ok = client.is_connected()
    print(f"  Tiempo: {time.time()-start:.1f}s  Sigue conectado: {still_ok}")
    print(f"  Resultado: {'PASS' if still_ok else 'FAIL'}")

    # ------------------------------------------------------------------
    separator("FIN")
    client.publish("py/status", "online", qos=1, retain=True)
    time.sleep(0.3)
    client.disconnect()
    client.loop_stop()
    print("  Tests completados.")


if __name__ == "__main__":
    run_tests()
