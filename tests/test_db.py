from unittest.mock import MagicMock

import pytest

import db


def database(monkeypatch):
    conn = MagicMock()
    cursor = conn.cursor.return_value.__enter__.return_value
    conn.__enter__.return_value = conn
    monkeypatch.setattr(db, "connect", lambda: conn)
    return conn, cursor


def test_history_uses_parameters_and_chronological_order(monkeypatch):
    _, cursor = database(monkeypatch)
    cursor.fetchall.return_value = [{"role": "user", "content": "Hi"}]
    assert db.history("session-id", 12) == [{"role": "user", "content": "Hi"}]
    query, parameters = cursor.execute.call_args.args
    assert parameters == ("session-id", 12)
    assert "session-id" not in query
    assert "ORDER BY id DESC" in query and "recent ORDER BY id" in query


def test_exchange_commits_both_messages_together(monkeypatch):
    conn, cursor = database(monkeypatch)
    db.save_exchange("session-id", "Hi", "Hello")
    assert cursor.executemany.call_args.args[1] == [
        ("session-id", "user", "Hi"), ("session-id", "assistant", "Hello"),
    ]
    conn.commit.assert_called_once()


def test_failed_exchange_never_commits(monkeypatch):
    conn, cursor = database(monkeypatch)
    cursor.executemany.side_effect = db.DatabaseError("write failed")
    with pytest.raises(db.DatabaseError):
        db.save_exchange("session-id", "Hi", "Hello")
    conn.commit.assert_not_called()
