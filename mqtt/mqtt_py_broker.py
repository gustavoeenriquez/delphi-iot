#!/usr/bin/env python3
"""
Broker MQTT en Python para probar el cliente Delphi.

Wrapper que delega en mqtt_mini_broker.py (sin dependencias externas).
Alternativamente usa Mosquitto — ver instrucciones al final.

Uso:
    python mqtt_py_broker.py [port]
    python mqtt_py_broker.py 1884
"""

import sys, os, runpy

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 1884
sys.argv = [sys.argv[0], str(PORT)]

# Delegate to the pure-Python broker (no dependencies)
mini = os.path.join(os.path.dirname(__file__), "mqtt_mini_broker.py")
runpy.run_path(mini, run_name="__main__")


# =============================================================================
# ALTERNATIVA: Mosquitto (más robusto, soporta MQTT 5.0 completo)
# =============================================================================
#
# Windows:
#   1. Descargar de https://mosquitto.org/download/
#   2. Instalar (incluye mosquitto.exe en C:\Program Files\mosquitto\)
#   3. Crear mosquitto_test.conf:
#
#       listener 1884
#       allow_anonymous true
#
#   4. Ejecutar:
#       "C:\Program Files\mosquitto\mosquitto.exe" -c mosquitto_test.conf -v
#
# Linux/WSL:
#   sudo apt install mosquitto
#   mosquitto -p 1884 -v
#
# Cliente Python de prueba (subscriber) para escuchar todo lo que publique Delphi:
#
#   import paho.mqtt.client as mqtt
#
#   def on_connect(c, ud, f, rc, p=None):
#       c.subscribe("#", qos=2)
#       print("Suscrito a todo (#)")
#
#   def on_message(c, ud, msg):
#       print(f"[{msg.topic}] QoS={msg.qos} retain={msg.retain}: {msg.payload.decode()}")
#
#   c = mqtt.Client("py-monitor", protocol=mqtt.MQTTv311)
#   c.on_connect = on_connect
#   c.on_message = on_message
#   c.connect("127.0.0.1", 1884)
#   c.loop_forever()
#
# =============================================================================
