import logging
import os

from flask import Flask


def create_app():
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(name)s] %(levelname)s %(message)s",
    )

    app = Flask(__name__)

    # Config DB host/port/name — pas de secret, juste de la topologie réseau
    app.config['DB_HOST'] = os.getenv('DB_HOST', 'localhost')
    app.config['DB_PORT'] = os.getenv('DB_PORT', '5432')
    app.config['DB_NAME'] = os.getenv('DB_NAME', 'flask_db')
    app.config['REDIS_HOST'] = os.getenv('REDIS_HOST', 'localhost')
    app.config['REDIS_PORT'] = int(os.getenv('REDIS_PORT', '6379'))

    # ⚠️ Plus de DB_USER ni DB_PASSWORD en variable d'env !
    # Les credentials PostgreSQL sont générés dynamiquement par Vault.
    from .vault_client import init_vault
    init_vault(app)

    from . import routes
    app.register_blueprint(routes.bp)

    return app


# Instance pour Flask CLI
app = create_app()
