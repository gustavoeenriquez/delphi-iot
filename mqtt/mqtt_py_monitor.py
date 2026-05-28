#!/usr/bin/env python3
"""
Monitor Python: se suscribe a '#' y muestra todo lo que llegue.
Útil para verificar que el cliente Delphi publica correctamente
contra cualquier broker (Python, Mosquitto, HiveMQ, etc.)

Instalar: pip install paho-mqtt
Uso:      python mqtt_py_monitor.py [host] [port]
"""

import sys
import time
import paho.mqtt.client as mqtt

HOST = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 1884

msg_count = 0

def on_connect(client, userdata, flags, rc, properties=None):
    if rc == 0:
        client.subscribe("#", qos=2)
        print(f"[OK] Conectado a {HOST}:{PORT}  — suscrito a '#' (QoS 2)")
        print(f"{'─'*60}")
    else:
        print(f"[ERR] Conexión rechazada rc={rc}")

def on_disconnect(client, userdata, rc, properties=None):
    print(f"\n[DISCONNECT] rc={rc}")

def on_message(client, userdata, msg):
    global msg_count
    msg_count += 1
    try:
        payload = msg.payload.decode("utf-8")
    except Exception:
        payload = msg.payload.hex()

    tags = []
    if msg.retain: tags.append("RETAIN")
    tag_str = f"  [{', '.join(tags)}]" if tags else ""

    ts = time.strftime("%H:%M:%S")
    print(f"[{ts}] #{msg_count:04d}  {msg.topic}  QoS={msg.qos}{tag_str}")
    print(f"         payload = {payload!r}")

def on_subscribe(client, userdata, mid, granted_qos, properties=None):
    pass  # silencio

client = mqtt.Client(
    client_id="py-monitor",
    protocol=mqtt.MQTTv311,
    clean_session=True,
)
client.on_connect    = on_connect
client.on_disconnect = on_disconnect
client.on_message    = on_message
client.on_subscribe  = on_subscribe

print(f"Conectando a {HOST}:{PORT} …")
try:
    client.connect(HOST, PORT, keepalive=60)
    client.loop_forever()
except KeyboardInterrupt:
    print(f"\nTotal mensajes recibidos: {msg_count}")
    client.disconnect()
except Exception as e:
    print(f"[ERROR] {e}")
