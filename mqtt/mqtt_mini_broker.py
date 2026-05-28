#!/usr/bin/env python3
"""
Broker MQTT 3.1.1 mínimo en Python puro (sin dependencias externas).
Soporta QoS 0/1/2, wildcards + y #, retained, LWT.
Uso: python mqtt_mini_broker.py [port]
"""

import sys
import socket
import threading
import struct
import time

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 1884

# ─── Codecs MQTT ────────────────────────────────────────────────────────────

def read_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("socket closed")
        buf += chunk
    return buf

def decode_remaining(sock):
    mul, val, shift = 1, 0, 0
    while True:
        b = read_exact(sock, 1)[0]
        val += (b & 0x7F) * mul
        mul <<= 7
        if not (b & 0x80):
            return val
        if shift >= 21:
            raise ValueError("bad remaining length")
        shift += 7

def encode_remaining(n):
    out = []
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            b |= 0x80
        out.append(b)
        if not n:
            return bytes(out)

def decode_str(data, pos):
    l = struct.unpack_from(">H", data, pos)[0]
    s = data[pos+2:pos+2+l].decode("utf-8")
    return s, pos+2+l

def decode_bytes(data, pos):
    l = struct.unpack_from(">H", data, pos)[0]
    return data[pos+2:pos+2+l], pos+2+l

def encode_str(s):
    b = s.encode("utf-8")
    return struct.pack(">H", len(b)) + b

def encode_bytes(b):
    return struct.pack(">H", len(b)) + b

def read_packet(sock):
    hdr = read_exact(sock, 1)[0]
    rem = decode_remaining(sock)
    body = read_exact(sock, rem) if rem else b""
    return hdr, body

def send_raw(sock, data):
    sock.sendall(data)

def make_packet(ptype, flags, body):
    return bytes([ptype << 4 | flags]) + encode_remaining(len(body)) + body

# ─── Topic matching ─────────────────────────────────────────────────────────

def topic_matches(filt, topic):
    fp = filt.split("/")
    tp = topic.split("/")
    i = 0
    while i < len(fp):
        if fp[i] == "#":
            return True
        if i >= len(tp):
            return False
        if fp[i] != "+" and fp[i] != tp[i]:
            return False
        i += 1
    return i == len(tp)

# ─── Broker state ───────────────────────────────────────────────────────────

lock         = threading.Lock()
clients      = {}    # client_id -> {sock, subs, qos2_in, qos2_out, pid}
retained     = {}    # topic -> payload
will_store   = {}    # client_id -> (topic, payload, qos)
pid_counter  = 0

def next_broker_pid():
    global pid_counter
    with lock:
        pid_counter = (pid_counter % 65535) + 1
        return pid_counter

def log(msg):
    ts = time.strftime("%H:%M:%S")
    print(f"[{ts}] {msg}", flush=True)

# ─── Message delivery ───────────────────────────────────────────────────────

def deliver(topic, payload, pub_qos, retain_flag):
    with lock:
        targets = list(clients.items())
        ret_copy = dict(retained)

    if retain_flag and payload:
        with lock:
            retained[topic] = payload
    elif retain_flag and not payload:
        with lock:
            retained.pop(topic, None)

    for cid, info in targets:
        sock = info.get("sock")
        if sock is None:
            continue
        for filt, sub_qos in list(info.get("subs", {}).items()):
            if topic_matches(filt, topic):
                eff_qos = min(pub_qos, sub_qos)
                send_publish(sock, topic, payload, eff_qos, False, info)
                break

def send_publish(sock, topic, payload, qos, retain, client_info):
    flags = (qos << 1) | (1 if retain else 0)
    body  = encode_str(topic)
    if qos > 0:
        pid = next_broker_pid()
        body += struct.pack(">H", pid)
        if qos == 2:
            with lock:
                client_info.setdefault("qos2_out", {})[pid] = (topic, payload)
    body += payload
    try:
        send_raw(sock, make_packet(3, flags, body))
    except Exception:
        pass

# ─── Handle one client ──────────────────────────────────────────────────────

def handle_client(sock, addr):
    client_id   = None
    clean_disc  = False

    try:
        sock.settimeout(120)
        hdr, body = read_packet(sock)
        ptype = hdr >> 4

        if ptype != 1:  # CONNECT
            return

        # Parse CONNECT
        pos = 0
        proto, pos = decode_str(body, pos)
        level = body[pos]; pos += 1
        flags = body[pos]; pos += 1
        keepalive = struct.unpack_from(">H", body, pos)[0]; pos += 2

        if level not in (4, 5):
            send_raw(sock, make_packet(2, 0, b"\x00\x01"))  # bad protocol
            return

        # Skip MQTT5 connect properties
        if level == 5:
            prop_len = body[pos]; pos += 1 + prop_len

        cid, pos = decode_str(body, pos)
        if not cid:
            cid = f"auto-{id(sock) & 0xFFFF}"

        has_will     = bool(flags & 0x04)
        has_username = bool(flags & 0x80)
        has_password = bool(flags & 0x40)

        will_topic = will_payload = None
        will_qos   = 0
        if has_will:
            if level == 5:
                wp_len = body[pos]; pos += 1 + wp_len
            will_topic,   pos = decode_str(body, pos)
            will_payload, pos = decode_bytes(body, pos)
            will_qos = (flags >> 3) & 0x03

        if has_username:
            _, pos = decode_str(body, pos)
        if has_password:
            _, pos = decode_bytes(body, pos)

        client_id = cid

        # Displace existing session
        with lock:
            if cid in clients and clients[cid].get("sock"):
                try:
                    clients[cid]["sock"].close()
                except Exception:
                    pass
            clients[cid] = {"sock": sock, "subs": {}, "qos2_in": {}, "qos2_out": {}}
            if has_will:
                will_store[cid] = (will_topic, will_payload, will_qos)
            else:
                will_store.pop(cid, None)

        # CONNACK
        send_raw(sock, make_packet(2, 0, b"\x00\x00"))
        log(f"[CONNECT] {cid}  proto=MQTT{level}  keepalive={keepalive}s  from={addr[0]}")

        # Send retained messages for any existing subscriptions (empty now)
        sock.settimeout(max(keepalive * 1.5, 5) if keepalive else 120)

        # Main loop
        while True:
            hdr, body = read_packet(sock)
            ptype = hdr >> 4

            if ptype == 8:    # SUBSCRIBE
                pid  = struct.unpack_from(">H", body)[0]
                pos  = 2
                new_subs = {}
                while pos < len(body):
                    filt, pos = decode_str(body, pos)
                    qos = body[pos]; pos += 1
                    new_subs[filt] = qos
                    log(f"[SUB]  {cid} -> {filt!r} QoS={qos}")
                with lock:
                    clients[cid]["subs"].update(new_subs)
                # SUBACK
                codes = bytes([qos for qos in new_subs.values()])
                send_raw(sock, make_packet(9, 0, struct.pack(">H", pid) + codes))
                # Deliver retained
                with lock:
                    ret_copy = dict(retained)
                for topic, payload in ret_copy.items():
                    for filt, qos in new_subs.items():
                        if topic_matches(filt, topic):
                            eff = min(qos, 0)
                            flags2 = (eff << 1) | 1
                            body2 = encode_str(topic) + payload
                            try:
                                send_raw(sock, make_packet(3, flags2, body2))
                            except Exception:
                                pass
                            break

            elif ptype == 10:  # UNSUBSCRIBE
                pid = struct.unpack_from(">H", body)[0]
                pos = 2
                while pos < len(body):
                    filt, pos = decode_str(body, pos)
                    with lock:
                        clients[cid]["subs"].pop(filt, None)
                    log(f"[UNSUB] {cid} -> {filt!r}")
                send_raw(sock, make_packet(11, 0, struct.pack(">H", pid)))

            elif ptype == 3:   # PUBLISH
                flags2  = hdr & 0x0F
                qos     = (flags2 >> 1) & 0x03
                retain  = bool(flags2 & 0x01)
                pos     = 0
                topic, pos = decode_str(body, pos)
                pid = 0
                if qos > 0:
                    pid = struct.unpack_from(">H", body, pos)[0]; pos += 2
                payload = body[pos:]
                log(f"[PUB]  {cid} -> {topic!r}  QoS={qos}  {len(payload)}B")
                if qos == 0:
                    deliver(topic, payload, qos, retain)
                elif qos == 1:
                    deliver(topic, payload, qos, retain)
                    send_raw(sock, make_packet(4, 0, struct.pack(">H", pid)))  # PUBACK
                elif qos == 2:
                    with lock:
                        clients[cid]["qos2_in"][pid] = (topic, payload, retain)
                    send_raw(sock, make_packet(5, 0, struct.pack(">H", pid)))  # PUBREC

            elif ptype == 6:   # PUBREL
                pid = struct.unpack_from(">H", body)[0]
                with lock:
                    entry = clients[cid]["qos2_in"].pop(pid, None)
                if entry:
                    deliver(entry[0], entry[1], 2, entry[2])
                send_raw(sock, make_packet(7, 0, struct.pack(">H", pid)))  # PUBCOMP

            elif ptype == 4:   # PUBACK (from subscriber after we sent QoS1)
                pass

            elif ptype == 5:   # PUBREC (from subscriber after we sent QoS2)
                pid = struct.unpack_from(">H", body)[0]
                send_raw(sock, make_packet(6, 2, struct.pack(">H", pid)))  # PUBREL

            elif ptype == 7:   # PUBCOMP
                pid = struct.unpack_from(">H", body)[0]
                with lock:
                    clients[cid].get("qos2_out", {}).pop(pid, None)

            elif ptype == 12:  # PINGREQ
                send_raw(sock, make_packet(13, 0, b""))
                log(f"[PING] {cid}")

            elif ptype == 14:  # DISCONNECT
                clean_disc = True
                log(f"[DISCONNECT] {cid} (clean)")
                break

    except (ConnectionError, OSError, socket.timeout) as e:
        if client_id:
            log(f"[DISCONNECT] {client_id} (abrupt: {type(e).__name__})")
    except Exception as e:
        if client_id:
            log(f"[ERROR] {client_id}: {e}")
    finally:
        if client_id:
            # Publish LWT if not clean disconnect
            if not clean_disc:
                with lock:
                    wt = will_store.pop(client_id, None)
                if wt:
                    log(f"[LWT]  {client_id} -> {wt[0]!r}")
                    deliver(wt[0], wt[1], wt[2], False)
            with lock:
                if client_id in clients and clients[client_id].get("sock") is sock:
                    del clients[client_id]
                will_store.pop(client_id, None)
        try:
            sock.close()
        except Exception:
            pass

# ─── Main ───────────────────────────────────────────────────────────────────

def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", PORT))
    srv.listen(50)
    print(f"{'='*50}")
    print(f"  Broker MQTT Python (puro)  puerto {PORT}")
    print(f"  Ctrl+C para detener")
    print(f"{'='*50}\n")
    try:
        while True:
            sock, addr = srv.accept()
            t = threading.Thread(target=handle_client, args=(sock, addr), daemon=True)
            t.start()
    except KeyboardInterrupt:
        pass
    finally:
        srv.close()
        print("\nBroker detenido.")

if __name__ == "__main__":
    main()
