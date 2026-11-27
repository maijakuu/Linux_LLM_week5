"""Week 5 chat, served directly under /viikko5/ behind Nginx."""
import hmac
import os
import re
import secrets
import threading
from pathlib import Path

import requests
from flask import Flask, jsonify, redirect, render_template, request, session, url_for

import db

PREFIX = "/viikko5"
MAX_MESSAGE_LENGTH = 2000
# One worker serves several HTTP threads; only one inference runs at a time on this small VM.
inference_lock = threading.Lock()


def create_app(config=None):
    app = Flask(__name__, static_url_path=PREFIX + "/static")
    app.config.update(
        SECRET_KEY=os.environ.get("SECRET_KEY"),
        SESSION_COOKIE_NAME="week5_session",
        SESSION_COOKIE_PATH=PREFIX + "/",
        SESSION_COOKIE_HTTPONLY=True,
        SESSION_COOKIE_SAMESITE="Lax",
        SESSION_COOKIE_SECURE=os.environ.get("COOKIE_SECURE", "false").lower() == "true",
        MAX_CONTENT_LENGTH=16 * 1024,
        MODEL=os.environ.get("OLLAMA_MODEL", "qwen2.5:0.5b"),
        OLLAMA_URL=os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434"),
        REVISION_FILE=Path(__file__).with_name("REVISION"),
    )
    if config:
        app.config.update(config)
    if not app.config["SECRET_KEY"]:
        raise RuntimeError("SECRET_KEY must be supplied in the server environment")

    @app.before_request
    def prepare_session():
        if request.path in (PREFIX + "/", PREFIX + "/api/history", PREFIX + "/api/chat"):
            if "conversation" not in session:
                session["conversation"] = secrets.token_hex(32)
                session["csrf"] = secrets.token_hex(32)
            if request.method == "POST" and not hmac.compare_digest(
                request.headers.get("X-CSRF-Token", ""), session["csrf"]
            ):
                return jsonify(error="Please reload the page before sending a message."), 403

    @app.after_request
    def protect_response(response):
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Referrer-Policy"] = "same-origin"
        response.headers["Content-Security-Policy"] = (
            "default-src 'self'; script-src 'self'; style-src 'self'; "
            "connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'"
        )
        if not request.path.startswith(PREFIX + "/static/"):
            response.headers["Cache-Control"] = "no-store"
        return response

    @app.get(PREFIX)
    def trailing_slash():
        return redirect(url_for("index"), code=308)

    @app.get(PREFIX + "/")
    def index():
        return render_template("index.html", model=app.config["MODEL"], csrf=session["csrf"])

    @app.get(PREFIX + "/documentation")
    def documentation():
        return render_template("documentation.html")

    @app.get(PREFIX + "/health")
    def health():
        try:
            revision = Path(app.config["REVISION_FILE"]).read_text().strip()
        except OSError:
            return jsonify(status="unreleased"), 503
        if not re.fullmatch(r"[0-9a-f]{40}", revision):
            return jsonify(status="invalid revision"), 503
        try:
            db.ping()
            response = requests.get(app.config["OLLAMA_URL"] + "/api/tags", timeout=5)
            response.raise_for_status()
            models = response.json()["models"]
            if app.config["MODEL"] not in [m["name"] for m in models]:
                raise ValueError("Configured model is not installed")
        except (db.DatabaseError, requests.RequestException, ValueError, KeyError, TypeError):
            app.logger.warning("Health check dependency unavailable")
            return jsonify(status="unavailable", commit=revision), 503
        return jsonify(status="ok", commit=revision, model=app.config["MODEL"])

    @app.get(PREFIX + "/api/history")
    def history():
        try:
            return jsonify(messages=db.history(session["conversation"]))
        except db.DatabaseError:
            app.logger.warning("Conversation database unavailable")
            return jsonify(error="Conversation history is temporarily unavailable."), 503

    @app.post(PREFIX + "/api/chat")
    def chat():
        data = request.get_json(silent=True)
        if not isinstance(data, dict) or not isinstance(data.get("message"), str):
            return jsonify(error="Enter a message."), 400
        message = data["message"].strip()
        if not message or len(message) > MAX_MESSAGE_LENGTH:
            return jsonify(error="Use between 1 and 2000 characters."), 400
        if not inference_lock.acquire(blocking=False):
            return jsonify(error="The model is busy. Please try again shortly."), 429
        try:
            past = db.history(session["conversation"], limit=12)
            response = requests.post(
                app.config["OLLAMA_URL"] + "/api/chat",
                json={
                    "model": app.config["MODEL"],
                    "messages": [
                        {"role": "system", "content": "You are a helpful assistant. "
                         "Reply briefly in the same language as the user."},
                        *past,
                        {"role": "user", "content": message},
                    ],
                    "stream": False,
                    "keep_alive": "5m",
                    "options": {"num_ctx": 2048, "num_predict": 256},
                },
                timeout=(5, 180),
            )
            response.raise_for_status()
            reply = response.json()["message"]["content"]
            if not isinstance(reply, str) or not reply.strip():
                raise ValueError("Empty model reply")
            db.save_exchange(session["conversation"], message, reply)
            return jsonify(reply=reply)
        except db.DatabaseError:
            app.logger.warning("Conversation database unavailable")
            return jsonify(error="The conversation could not be saved. Please try again."), 503
        except (requests.RequestException, ValueError, KeyError, TypeError):
            app.logger.warning("Local model unavailable")
            return jsonify(error="The local model could not reply. Please try again."), 503
        finally:
            inference_lock.release()

    @app.errorhandler(413)
    def too_large(error):
        return jsonify(error="The message is too large."), 413

    return app
