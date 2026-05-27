import json

from flask import Blueprint, current_app, jsonify, request

from .config import get_db_connection, get_redis_client
from .models import create_user, get_all_users, init_db
from .vault_client import get_vault

bp = Blueprint('main', __name__)


@bp.route('/health', methods=['GET'])
def health():
    """Healthcheck endpoint"""
    health_status = {'status': 'healthy', 'api': 'ok'}

    # PostgreSQL : ouvre/ferme une connexion avec les creds Vault courants
    try:
        conn = get_db_connection()
        conn.close()
        health_status['database'] = 'ok'
    except Exception as e:
        health_status['database'] = f'error: {str(e)}'
        health_status['status'] = 'unhealthy'

    # Redis
    try:
        get_redis_client().ping()
        health_status['redis'] = 'ok'
    except Exception as e:
        health_status['redis'] = f'error: {str(e)}'
        health_status['status'] = 'unhealthy'

    # Vault
    try:
        vault = get_vault()
        health_status['vault'] = 'ok' if vault.client.is_authenticated() else 'unauthenticated'
    except Exception as e:
        health_status['vault'] = f'error: {str(e)}'
        health_status['status'] = 'unhealthy'

    return jsonify(health_status), 200 if health_status['status'] == 'healthy' else 503


@bp.route('/vault/info', methods=['GET'])
def vault_info():
    """
    Endpoint pédagogique : montre l'utilisateur PostgreSQL dynamique courant
    et son lease Vault. Pratique pour observer la rotation en direct.
    Ne renvoie JAMAIS le password.
    """
    return jsonify(get_vault().get_lease_info()), 200


@bp.route('/init', methods=['POST'])
def initialize():
    """Initialiser la base de données"""
    try:
        init_db()
        return jsonify({'message': 'Database initialized successfully'}), 201
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@bp.route('/users', methods=['GET'])
def get_users():
    """Récupérer tous les utilisateurs (avec cache Redis)"""
    redis_client = get_redis_client()

    cached = redis_client.get('users:all')
    if cached:
        return jsonify({'users': json.loads(cached), 'source': 'cache'}), 200

    users = get_all_users()
    redis_client.setex('users:all', 60, json.dumps(users))
    return jsonify({'users': users, 'source': 'database'}), 200


@bp.route('/users', methods=['POST'])
def add_user():
    """Créer un nouvel utilisateur"""
    data = request.get_json()
    if not data or 'name' not in data or 'email' not in data:
        return jsonify({'error': 'Missing name or email'}), 400

    user_id = create_user(data['name'], data['email'])
    if user_id is None:
        return jsonify({'error': 'Email already exists'}), 409

    get_redis_client().delete('users:all')
    return jsonify({'id': user_id, 'name': data['name'], 'email': data['email']}), 201


@bp.route('/', methods=['GET'])
def index():
    """Page d'accueil"""
    return jsonify({
        'message': 'Flask API - TP Vault Dynamic PostgreSQL + SOPS',
        'endpoints': {
            'health': 'GET /health',
            'vault_info': 'GET /vault/info',
            'init': 'POST /init',
            'users': 'GET /users',
            'create_user': 'POST /users',
        },
    }), 200
