import os
import socket
import sys

import mysql.connector
from flask import Flask

app = Flask(__name__)

STUDENT_ID = "136651254"
DB_HOST = os.environ["DB_HOST"]              # from ConfigMap web-config-136651254
DB_USER = os.getenv("DB_USER", "root")
DB_PASSWORD = os.environ["DB_PASSWORD"]      # from Secret mysql-secret-136651254
DB_NAME = os.getenv("DB_NAME", "clinicdb")


def log(msg):
    print(f"[{STUDENT_ID}] {msg}", file=sys.stderr, flush=True)


def query_db():
    """Resolve the Service name and query on EVERY call (no pooling, no DNS caching)."""
    try:
        addr = socket.gethostbyname(DB_HOST)
    except socket.gaierror as e:
        raise RuntimeError(f"DNS RESOLUTION FAILED for '{DB_HOST}': {e}") from e
    try:
        conn = mysql.connector.connect(
            host=DB_HOST, user=DB_USER, password=DB_PASSWORD,
            database=DB_NAME, connection_timeout=3,
        )
        try:
            cur = conn.cursor()
            cur.execute("SELECT id, student_id, message FROM students ORDER BY id")
            rows = cur.fetchall()
        finally:
            conn.close()
    except Exception as e:
        raise RuntimeError(
            f"DB CONNECTION FAILED to '{DB_HOST}:3306' (resolved {addr}): "
            f"{type(e).__name__}: {e}"
        ) from e
    return addr, rows


@app.route("/")
def index():
    try:
        addr, rows = query_db()
    except RuntimeError as e:
        log(f"ERROR {e}")
        body = (f"Student ID: {STUDENT_ID}\nPod: {socket.gethostname()}\n"
                f"ERROR: {e}\n")
        return body, 503, {"Content-Type": "text/plain"}
    lines = [
        f"Student ID: {STUDENT_ID}",
        f"Connected to: {DB_HOST} (resolved {addr})",
        f"Pod: {socket.gethostname()}",
        "Database rows:",
    ] + [f"  {r[0]} | {r[1]} | {r[2]}" for r in rows]
    return "\n".join(lines) + "\n", 200, {"Content-Type": "text/plain"}


@app.route("/ready")
def ready():
    try:
        query_db()
        return "ready\n", 200
    except RuntimeError as e:
        log(f"READINESS FAILED {e}")
        return f"not ready: {e}\n", 503
