from unittest.mock import Mock

import pytest
import requests

import app as chat_app
import db


@pytest.fixture
def environment(monkeypatch, tmp_path):
    revision = tmp_path / "REVISION"
    revision.write_text("a" * 40)
    app = chat_app.create_app({
        "TESTING": True, "SECRET_KEY": "test-only-secret", "REVISION_FILE": revision,
    })
    histories = {}

    def history(conversation, limit=100):
        return histories.get(conversation, [])[-limit:]

    def save(conversation, message, reply):
        histories.setdefault(conversation, []).extend([
            {"role": "user", "content": message},
            {"role": "assistant", "content": reply},
        ])

    monkeypatch.setattr(db, "history", Mock(side_effect=history))
    monkeypatch.setattr(db, "save_exchange", Mock(side_effect=save))
    monkeypatch.setattr(db, "ping", Mock())
    model = Mock()
    model.json.return_value = {"message": {"content": "Hello from the local model!"}}
    monkeypatch.setattr(requests, "post", Mock(return_value=model))
    tags = Mock()
    tags.json.return_value = {"models": [{"name": "qwen2.5:0.5b"}]}
    monkeypatch.setattr(requests, "get", Mock(return_value=tags))
    return app, app.test_client(), revision


def headers(client):
    client.get("/viikko5/")
    with client.session_transaction(path="/viikko5/") as session:
        return {"X-CSRF-Token": session["csrf"]}


def test_requires_session_secret(monkeypatch):
    monkeypatch.delenv("SECRET_KEY", raising=False)
    with pytest.raises(RuntimeError, match="SECRET_KEY"):
        chat_app.create_app()


def test_page_static_and_links_use_subpath(environment):
    _, client, _ = environment
    response = client.get("/viikko5/")
    assert response.status_code == 200
    assert b'/viikko5/static/styles.css' in response.data
    assert b'/viikko5/static/app.js' in response.data
    assert b'/viikko5/documentation' in response.data
    assert client.get("/viikko5/static/styles.css").status_code == 200
    assert client.get("/viikko5/documentation").status_code == 200
    assert client.get("/viikko5").headers["Location"] == "/viikko5/"
    assert client.get("/").status_code == 404


def test_cookie_is_session_only_and_scoped(environment):
    response = environment[1].get("/viikko5/")
    cookie = response.headers["Set-Cookie"]
    assert "HttpOnly" in cookie and "SameSite=Lax" in cookie
    assert "Path=/viikko5/" in cookie
    assert "Expires=" not in cookie and "Max-Age=" not in cookie


def test_chat_saves_pair_and_survives_page_reload(environment):
    _, client, _ = environment
    token = headers(client)
    response = client.post("/viikko5/api/chat", json={"message": "Hi"}, headers=token)
    assert response.status_code == 200
    assert response.json["reply"] == "Hello from the local model!"
    client.get("/viikko5/")
    assert client.get("/viikko5/api/history").json["messages"] == [
        {"role": "user", "content": "Hi"},
        {"role": "assistant", "content": "Hello from the local model!"},
    ]
    payload = requests.post.call_args.kwargs["json"]
    assert payload["stream"] is False
    assert payload["messages"][-1] == {"role": "user", "content": "Hi"}
    assert requests.post.call_args.args[0] == "http://127.0.0.1:11434/api/chat"


def test_new_session_cannot_read_another_conversation(environment):
    app, client, _ = environment
    token = headers(client)
    client.post("/viikko5/api/chat", json={"message": "Private test"}, headers=token)
    other = app.test_client()
    assert other.get("/viikko5/api/history").json == {"messages": []}
    # A caller-supplied conversation ID is ignored; the server chooses it from the cookie.
    with client.session_transaction(path="/viikko5/") as session:
        old_id = session["conversation"]
    assert other.get(f"/viikko5/api/history?conversation={old_id}").json == {"messages": []}


def test_previous_messages_sent_to_model(environment):
    _, client, _ = environment
    token = headers(client)
    client.post("/viikko5/api/chat", json={"message": "My name is Ada"}, headers=token)
    client.post("/viikko5/api/chat", json={"message": "What is my name?"}, headers=token)
    assert [m["role"] for m in requests.post.call_args.kwargs["json"]["messages"]] == [
        "system", "user", "assistant", "user",
    ]


@pytest.mark.parametrize("data", [None, [], "hello", {}, {"message": 123},
                                       {"message": "  "}, {"message": "x" * 2001}])
def test_invalid_inputs_never_call_model(environment, data):
    client = environment[1]
    response = client.post("/viikko5/api/chat", json=data, headers=headers(client))
    assert response.status_code == 400
    requests.post.assert_not_called()
    db.save_exchange.assert_not_called()


def test_missing_csrf_is_rejected(environment):
    response = environment[1].post("/viikko5/api/chat", json={"message": "Hi"})
    assert response.status_code == 403
    requests.post.assert_not_called()


def test_model_failure_does_not_store_partial_exchange(environment):
    client = environment[1]
    requests.post.side_effect = requests.Timeout("test")
    assert client.post("/viikko5/api/chat", json={"message": "Hi"},
                       headers=headers(client)).status_code == 503
    db.save_exchange.assert_not_called()
    # The model lock is released even on failure.
    requests.post.side_effect = None
    assert client.post("/viikko5/api/chat", json={"message": "Retry"},
                       headers=headers(client)).status_code == 200


def test_database_failure_is_reported_without_exposing_details(environment):
    client = environment[1]
    db.save_exchange.side_effect = db.DatabaseError("password must stay private")
    response = client.post("/viikko5/api/chat", json={"message": "Hi"}, headers=headers(client))
    assert response.status_code == 503
    assert b"password" not in response.data


def test_model_busy_returns_retryable_response(environment):
    client = environment[1]
    token = headers(client)
    with chat_app.inference_lock:
        response = client.post("/viikko5/api/chat", json={"message": "Hi"}, headers=token)
    assert response.status_code == 429
    requests.post.assert_not_called()


def test_health_reads_deployed_commit_and_checks_dependencies(environment):
    _, client, revision = environment
    assert client.get("/viikko5/health").json["commit"] == "a" * 40
    revision.write_text("b" * 40)
    assert client.get("/viikko5/health").json["commit"] == "b" * 40
    db.ping.assert_called()
    requests.get.side_effect = requests.ConnectionError("offline")
    assert client.get("/viikko5/health").status_code == 503


def test_unreleased_build_never_claims_healthy(environment):
    _, client, revision = environment
    revision.unlink()
    assert client.get("/viikko5/health").status_code == 503


def test_missing_model_is_unhealthy(environment):
    requests.get.return_value.json.return_value = {"models": []}
    assert environment[1].get("/viikko5/health").status_code == 503


