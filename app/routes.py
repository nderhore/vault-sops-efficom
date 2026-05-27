import json

from flask import Blueprint, jsonify, request

from .config import get_db_connection, get_redis_client, read_db_creds
from .models import create_user, get_all_users, init_db

bp = Blueprint("main", __name__)


@bp.route("/health", methods=["GET"])
def health():
    status = {"status": "healthy", "api": "ok"}
    try:
        conn = get_db_connection()
        conn.close()
        status["database"] = "ok"
    except Exception as e:
        status["database"] = f"error: {e}"
        status["status"] = "unhealthy"
    try:
        get_redis_client().ping()
        status["redis"] = "ok"
    except Exception as e:
        status["redis"] = f"error: {e}"
        status["status"] = "unhealthy"
    return jsonify(status), 200 if status["status"] == "healthy" else 503


@bp.route("/vault/info", methods=["GET"])
def vault_info():
    """Affiche l'utilisateur PG dynamique courant (jamais le password)."""
    creds = read_db_creds()
    return jsonify({
        "username": creds.get("DB_USER"),
        "lease_id": creds.get("DB_LEASE_ID"),
        "lease_duration_seconds": creds.get("DB_LEASE_DURATION"),
        "source": "/shared/db.env (Vault Agent)",
    }), 200


@bp.route("/init", methods=["POST"])
def initialize():
    try:
        init_db()
        return jsonify({"message": "Database initialized successfully"}), 201
    except Exception as e:
        return jsonify({"error": str(e)}), 500


@bp.route("/users", methods=["GET"])
def get_users():
    redis_client = get_redis_client()
    cached = redis_client.get("users:all")
    if cached:
        return jsonify({"users": json.loads(cached), "source": "cache"}), 200
    users = get_all_users()
    redis_client.setex("users:all", 60, json.dumps(users))
    return jsonify({"users": users, "source": "database"}), 200


@bp.route("/users", methods=["POST"])
def add_user():
    data = request.get_json()
    if not data or "name" not in data or "email" not in data:
        return jsonify({"error": "Missing name or email"}), 400
    user_id = create_user(data["name"], data["email"])
    if user_id is None:
        return jsonify({"error": "Email already exists"}), 409
    get_redis_client().delete("users:all")
    return jsonify({"id": user_id, "name": data["name"], "email": data["email"]}), 201


@bp.route("/", methods=["GET"])
def index():
    return jsonify({
        "message": "Flask API - TP Vault Agent + SOPS (version ops)",
        "endpoints": {
            "health": "GET /health",
            "vault_info": "GET /vault/info",
            "init": "POST /init",
            "users": "GET /users",
            "create_user": "POST /users",
        },
    }), 200
