"""
Connexions PostgreSQL et Redis.

PostgreSQL : credentials dynamiques fournis par Vault (changent dans le temps).
Redis      : pas de secret (cache local, réseau backend isolé).
"""
import psycopg2
import redis
from flask import current_app

from .vault_client import get_vault


def get_db_connection():
    """
    Crée une connexion PostgreSQL avec les credentials DYNAMIQUES de Vault.

    À chaque appel, on récupère les credentials courants : si Vault les a
    rotés en arrière-plan, les nouvelles connexions utiliseront automatiquement
    le nouveau couple user/password.
    """
    creds = get_vault().get_credentials()
    return psycopg2.connect(
        host=current_app.config['DB_HOST'],
        port=current_app.config['DB_PORT'],
        database=current_app.config['DB_NAME'],
        user=creds['username'],
        password=creds['password'],
    )


def get_redis_client():
    """Créer un client Redis"""
    return redis.Redis(
        host=current_app.config['REDIS_HOST'],
        port=current_app.config['REDIS_PORT'],
        decode_responses=True,
    )
