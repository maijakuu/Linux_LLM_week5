"""MariaDB storage. Production never falls back to volatile memory."""
import os

import pymysql

DatabaseError = pymysql.MySQLError


def connect():
    return pymysql.connect(
        host=os.environ.get("DB_HOST", "127.0.0.1"),
        port=int(os.environ.get("DB_PORT", "3307")),
        user=os.environ["DB_USER"],
        password=os.environ["DB_PASSWORD"],
        database=os.environ.get("DB_NAME", "week5"),
        charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        connect_timeout=5,
        read_timeout=10,
        write_timeout=10,
    )


def history(conversation, limit=100):
    with connect() as conn, conn.cursor() as cursor:
        cursor.execute(
            "SELECT role, content FROM (SELECT id, role, content FROM messages "
            "WHERE conversation_id=%s ORDER BY id DESC LIMIT %s) recent ORDER BY id",
            (conversation, limit),
        )
        return list(cursor.fetchall())


def save_exchange(conversation, message, reply):
    # Both messages are committed together, so a failed reply never leaves a partial exchange.
    with connect() as conn, conn.cursor() as cursor:
        cursor.executemany(
            "INSERT INTO messages (conversation_id, role, content) VALUES (%s, %s, %s)",
            [(conversation, "user", message), (conversation, "assistant", reply)],
        )
        conn.commit()


def ping():
    with connect() as conn, conn.cursor() as cursor:
        cursor.execute("SELECT 1 FROM messages LIMIT 1")
