"""
Connexions PostgreSQL et Redis.

Les credentials PostgreSQL sont écrits par Vault Agent (sidecar) dans
/shared/db.env. L'app les relit à chaque connexion, donc quand Vault Agent
les renouvelle, la prochaine requête utilise automatiquement les nouvelles
valeurs. Aucun thread, aucune librairie tierce, juste de la lecture de fichier.
"""
import os

import psycopg2
import redis
from flask import current_app

CREDS_FILE = os.getenv("DB_CREDS_FILE", "/shared/db.env")


def read_db_creds():
    """Lit DB_USER / DB_PASSWORD depuis le fichier généré par Vault Agent."""
    creds = {}
    with open(CREDS_FILE) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                key, value = line.split("=", 1)
                creds[key] = value
    return creds


def get_db_connection():
    creds = read_db_creds()
    return psycopg2.connect(
        host=current_app.config["DB_HOST"],
        port=current_app.config["DB_PORT"],
        database=current_app.config["DB_NAME"],
        user=creds["DB_USER"],
        password=creds["DB_PASSWORD"],
    )


def get_redis_client():
    return redis.Redis(
        host=current_app.config["REDIS_HOST"],
        port=current_app.config["REDIS_PORT"],
        decode_responses=True,
    )
