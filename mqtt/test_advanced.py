#!/usr/bin/env python3
"""
Tests avanzados MQTT: sesiones persistentes, múltiples clientes simultáneos.
Uso: python test_advanced.py [host] [port]
"""

import sys
import time
import threading
import paho.mqtt.client as mqtt

HOST = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 1883

PASS_STR = "PASS"
FAIL_STR = "FAIL"

def separator(title):
    print(f"\n{'='*60}")
    print(f"  {title}")
    print(f"{'='*60}")

def make_client(cid, clean=True):
    return mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id=cid,
        protocol=mqtt.MQTTv311,
        clean_session=clean,
    )

def connect_sync(client, host=HOST, port=PORT, timeout=5):
    """Connect and block until CONNACK received. Returns (ok, session_present)."""
    ev = threading.Event()
    result = [False, False]
    orig = client.on_connect
    def _cb(c, ud, cf, rc, props):
        result[0] = not rc.is_failure
        result[1] = cf.session_present
        ev.set()
        if orig:
            orig(c, ud, cf, rc, props)
    client.on_connect = _cb
    client.connect(host, port)
    client.loop_start()
    ev.wait(timeout)
    return result[0], result[1]

# ---------------------------------------------------------------------------
# TEST 1: Persistent session — offline queue
# ---------------------------------------------------------------------------
def test_persistent_offline_queue():
    separator("TEST 1 — Sesión persistente: cola offline")

    received = []

    # A: connect with persistent session and subscribe
    a = make_client("persist-A", clean=False)
    a.on_message = lambda c, ud, msg: received.append(msg.payload.decode())
    ok, sp = connect_sync(a)
    if not ok:
        print("  [ERROR] No se pudo conectar A"); return False
    sub_ev = threading.Event()
    a.on_subscribe = lambda c, ud, mid, rcs, props: sub_ev.set()
    a.subscribe("persist/#", qos=1)
    sub_ev.wait(3)
    time.sleep(0.2)

    # Disconnect A (graceful)
    a.disconnect()
    a.loop_stop()
    time.sleep(0.4)
    print("  A desconectado (sesión persistente activa)")

    # B: publish 3 messages while A is offline
    b = make_client("persist-B", clean=True)
    connect_sync(b)
    for i in range(3):
        b.publish(f"persist/msg{i}", f"offline-{i}", qos=1)
        time.sleep(0.05)
    time.sleep(0.4)
    b.disconnect()
    b.loop_stop()
    print("  B publicó 3 mensajes QoS1 mientras A estaba offline")

    # A reconnects — should get SessionPresent=True and drain queue
    time.sleep(0.3)
    a2 = make_client("persist-A", clean=False)
    a2.on_message = lambda c, ud, msg: received.append(msg.payload.decode())
    ok2, sp2 = connect_sync(a2)
    time.sleep(1.5)   # allow broker to drain queue

    a2.disconnect()
    a2.loop_stop()

    print(f"  SessionPresent en reconexión : {sp2}  (esperado True)")
    print(f"  Mensajes recibidos           : {len(received)}  (esperado 3)  {received}")
    ok_sp   = sp2 == True
    ok_msgs = len(received) >= 3
    print(f"  SessionPresent=True          : {PASS_STR if ok_sp   else FAIL_STR}")
    print(f"  3 msgs offline entregados    : {PASS_STR if ok_msgs else FAIL_STR}")
    return ok_sp and ok_msgs

# ---------------------------------------------------------------------------
# TEST 2: CleanStart=True borra la sesión persistente
# ---------------------------------------------------------------------------
def test_clean_session_clears():
    separator("TEST 2 — CleanStart=True descarta sesión guardada")

    # Build a persistent session first
    c1 = make_client("clean-X", clean=False)
    connect_sync(c1)
    sub_ev = threading.Event()
    c1.on_subscribe = lambda c, ud, mid, rcs, props: sub_ev.set()
    c1.subscribe("clean/#", qos=1)
    sub_ev.wait(3)
    c1.disconnect()
    c1.loop_stop()
    time.sleep(0.4)
    print("  Sesión persistente creada para 'clean-X'")

    # Reconnect with CleanStart=True -> session_present must be False
    c2 = make_client("clean-X", clean=True)
    ok, sp = connect_sync(c2)
    c2.disconnect()
    c2.loop_stop()

    print(f"  SessionPresent con CleanStart=True: {sp}  (esperado False)")
    ok_res = (not sp)
    print(f"  Resultado: {PASS_STR if ok_res else FAIL_STR}")
    return ok_res

# ---------------------------------------------------------------------------
# TEST 3: Fan-out — 1 publisher -> N subscribers
# ---------------------------------------------------------------------------
def test_fanout():
    separator("TEST 3 — Fan-out (1 publisher -> 5 subscribers)")

    N_SUBS = 5
    N_MSGS = 10
    counts    = [0] * N_SUBS
    sub_ready = [threading.Event() for _ in range(N_SUBS)]
    clients   = []

    for i in range(N_SUBS):
        c = make_client(f"fanout-sub-{i}", clean=True)
        def _on_sub(cl, ud, mid, rcs, props, _i=i): sub_ready[_i].set()
        def _on_msg(cl, ud, msg, _i=i):             counts[_i] += 1
        c.on_subscribe = _on_sub
        c.on_message   = _on_msg
        connect_sync(c)
        c.subscribe("fanout/#", qos=0)
        clients.append(c)

    for ev in sub_ready:
        ev.wait(3)
    time.sleep(0.3)

    pub = make_client("fanout-pub", clean=True)
    connect_sync(pub)
    for i in range(N_MSGS):
        pub.publish(f"fanout/msg{i}", f"data-{i}", qos=0)
    time.sleep(1.5)
    pub.disconnect(); pub.loop_stop()
    for c in clients:
        c.disconnect(); c.loop_stop()

    print(f"  Mensajes por suscriptor: {counts}")
    ok = all(c == N_MSGS for c in counts)
    print(f"  Todos {N_SUBS} subs recibieron {N_MSGS} msgs: {PASS_STR if ok else FAIL_STR}")
    return ok

# ---------------------------------------------------------------------------
# TEST 4: Múltiples publishers simultáneos -> 1 subscriber
# ---------------------------------------------------------------------------
def test_multi_publisher():
    separator("TEST 4 — 5 publishers simultáneos -> 1 subscriber")

    N_PUBS = 5
    N_EACH = 10
    TOTAL  = N_PUBS * N_EACH
    received = []
    sub_ready = threading.Event()

    sub = make_client("multipub-sub", clean=True)
    sub.on_subscribe = lambda c, ud, mid, rcs, props: sub_ready.set()
    sub.on_message   = lambda c, ud, msg: received.append(msg.payload.decode())
    connect_sync(sub)
    sub.subscribe("multi/+", qos=1)
    sub_ready.wait(3)
    time.sleep(0.2)

    def publisher(idx):
        p = make_client(f"multipub-{idx}", clean=True)
        connect_sync(p)
        for i in range(N_EACH):
            p.publish(f"multi/pub{idx}", f"m-{idx}-{i}", qos=1)
        time.sleep(1.5)
        p.disconnect(); p.loop_stop()

    threads = [threading.Thread(target=publisher, args=(i,)) for i in range(N_PUBS)]
    for t in threads: t.start()
    for t in threads: t.join()

    time.sleep(3.0)
    sub.disconnect(); sub.loop_stop()

    print(f"  {N_PUBS} pubs × {N_EACH} = {TOTAL} esperados")
    print(f"  Recibidos : {len(received)}")
    ok = len(received) == TOTAL
    print(f"  Resultado : {PASS_STR if ok else FAIL_STR}")
    return ok

# ---------------------------------------------------------------------------
# TEST 5: 20 clientes simultáneos
# ---------------------------------------------------------------------------
def test_simultaneous_clients():
    separator("TEST 5 — 20 clientes simultáneos")

    N      = 20
    N_MSGS = 5
    counts    = [0] * N
    sub_ready = [threading.Event() for _ in range(N)]
    clients   = [None] * N

    def setup(i):
        c = make_client(f"stress-{i:02d}", clean=True)
        def _on_sub(cl, ud, mid, rcs, props, _i=i): sub_ready[_i].set()
        def _on_msg(cl, ud, msg, _i=i):             counts[_i] += 1
        c.on_subscribe = _on_sub
        c.on_message   = _on_msg
        connect_sync(c)
        c.subscribe("stress/#", qos=0)
        clients[i] = c

    threads = [threading.Thread(target=setup, args=(i,)) for i in range(N)]
    for t in threads: t.start()
    for t in threads: t.join()

    for ev in sub_ready:
        ev.wait(5)
    time.sleep(0.5)

    pub = make_client("stress-pub", clean=True)
    connect_sync(pub)
    for i in range(N_MSGS):
        pub.publish(f"stress/msg{i}", f"payload-{i}", qos=0)
    time.sleep(2.5)
    pub.disconnect(); pub.loop_stop()
    for c in clients:
        if c: c.disconnect(); c.loop_stop()

    full = sum(1 for c in counts if c == N_MSGS)
    print(f"  Counts: {counts}")
    print(f"  Clientes con {N_MSGS}/{N_MSGS} mensajes: {full}/{N}")
    ok = full == N
    print(f"  Resultado: {PASS_STR if ok else FAIL_STR}")
    return ok

# ---------------------------------------------------------------------------
# TEST 6: Persistent session con múltiples subscribers offline
# ---------------------------------------------------------------------------
def test_multi_persistent():
    separator("TEST 6 — 3 sesiones persistentes con cola offline")

    N = 3
    received = [[] for _ in range(N)]

    # Connect N persistent clients and subscribe
    clients = []
    for i in range(N):
        c = make_client(f"mp-client-{i}", clean=False)
        c.on_message = (lambda _i: lambda cl, ud, msg: received[_i].append(msg.payload.decode()))(i)
        connect_sync(c)
        sub_ev = threading.Event()
        c.on_subscribe = lambda cl, ud, mid, rcs, props, ev=sub_ev: ev.set()
        c.subscribe("mpersist/#", qos=1)
        sub_ev.wait(3)
        clients.append(c)

    # Disconnect all
    for c in clients:
        c.disconnect(); c.loop_stop()
    time.sleep(0.5)
    print(f"  {N} clientes persistentes desconectados")

    # Publish 5 messages while all are offline
    pub = make_client("mp-pub", clean=True)
    connect_sync(pub)
    for i in range(5):
        pub.publish(f"mpersist/msg{i}", f"queued-{i}", qos=1)
        time.sleep(0.05)
    time.sleep(0.4)
    pub.disconnect(); pub.loop_stop()
    print("  5 mensajes QoS1 publicados mientras todos offline")

    # Reconnect all and check queued messages
    time.sleep(0.3)
    sp_ok = [False] * N
    for i in range(N):
        c2 = make_client(f"mp-client-{i}", clean=False)
        c2.on_message = (lambda _i: lambda cl, ud, msg: received[_i].append(msg.payload.decode()))(i)
        ok, sp = connect_sync(c2)
        sp_ok[i] = sp
        clients[i] = c2

    time.sleep(2.0)
    for c in clients:
        c.disconnect(); c.loop_stop()

    print(f"  SessionPresent por cliente: {sp_ok}")
    print(f"  Mensajes recibidos: {[len(r) for r in received]} (esperado [5,5,5])")
    ok = all(sp_ok) and all(len(r) >= 5 for r in received)
    print(f"  Resultado: {PASS_STR if ok else FAIL_STR}")
    return ok

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
if __name__ == "__main__":
    results = {}
    results["Sesión persistente offline queue"]   = test_persistent_offline_queue()
    results["CleanStart borra sesión"]            = test_clean_session_clears()
    results["Fan-out 1->5"]                        = test_fanout()
    results["5 publishers simultáneos"]           = test_multi_publisher()
    results["20 clientes simultáneos"]            = test_simultaneous_clients()
    results["3 sesiones persistentes offline"]    = test_multi_persistent()

    separator("RESUMEN FINAL")
    all_pass = True
    for name, ok in results.items():
        status = PASS_STR if ok else FAIL_STR
        if not ok: all_pass = False
        print(f"  {status}  {name}")
    print()
    print(f"  {'[OK] TODOS LOS TESTS PASARON' if all_pass else '[!!] ALGUNOS TESTS FALLARON'}")
