#!/usr/bin/python3
"""Exercise pooled Redis connections against disposable Kitchen services."""

import json
import subprocess
import time
import uuid

from redis import Redis
from redis.exceptions import ConnectionError
from redis.sentinel import Sentinel


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def store(port):
    return Redis(host="127.0.0.1", port=port, password="test-persistent", socket_timeout=3)


queues = store(6401)
sessions = store(6402)
job_id = uuid.uuid4().hex
key = "session:" + job_id
queue = "queue:" + job_id
job = json.dumps({"jid": job_id, "class": "ExampleWorker", "args": []}).encode()
queues.lpush(queue, job)
sessions.setex(key, 2, job_id)
check(sessions.get(key) == job_id.encode(), "session missing")
check(queues.get(key) is None, "unexpected shared keyspace")
check(0 < sessions.pttl(key) <= 2000, "session TTL missing")

# Reuse the same connection pool after a genuine service interruption.
subprocess.run(["systemctl", "restart", "valkey-workload-queues"], check=True)
try:
    queues.ping()
except ConnectionError:
    queues.ping()
check(queues.brpop(queue, timeout=1) == (queue.encode(), job), "job lost after restart")
time.sleep(2.1)
check(sessions.get(key) is None, "expired session retained")

tls = dict(ssl=True, ssl_ca_certs="/etc/valkey/kitchen.crt", ssl_check_hostname=True,
           ssl_certfile="/etc/valkey/kitchen.crt", ssl_keyfile="/etc/valkey/kitchen.key",
           socket_timeout=3)
peers = [("127.0.0.1", port) for port in (26379, 26380, 26381)]
sentinel = Sentinel(peers, sentinel_kwargs=dict(tls, password="test-peers"),
                    password="test-data", **tls)
primary = sentinel.master_for("queue")
check(primary.ping() and primary.role()[0] == b"master", "Sentinel discovery failed")
