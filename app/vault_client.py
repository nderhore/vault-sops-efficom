"""
Client Vault pour l'API Flask.

Implémente le workflow du TP "Vault Dynamic PostgreSQL" :
  1. Authentification AppRole (role_id + secret_id chargés depuis SOPS)
  2. Lecture de credentials PostgreSQL dynamiques (TTL 1h)
  3. Renouvellement automatique du lease toutes les 45 min (avant expiration)
  4. Re-génération de nouveaux credentials si max_ttl atteint

→ Chaque instance de l'app obtient des credentials uniques, jetables.
→ Compromission = temporaire (TTL court).
"""
import logging
import os
import threading
import time

import hvac
import yaml

logger = logging.getLogger(__name__)


class VaultClient:
    """Client Vault avec AppRole et gestion automatique des leases."""

    # Seuil de renouvellement : on renouvelle bien avant l'expiration
    RENEW_RATIO = 0.75  # renouveler à 75% du TTL (ex: 45 min pour TTL 1h)

    def __init__(self, vault_addr, role_id, secret_id, db_role="flask-api-role"):
        self.vault_addr = vault_addr
        self.role_id = role_id
        self.secret_id = secret_id
        self.db_role = db_role

        self.client = hvac.Client(url=vault_addr)

        self._lease_id = None
        self._lease_duration = None
        self._creds = None
        self._lock = threading.Lock()

        self._authenticate()
        self.refresh_db_credentials()
        self._start_renewer()

    # ------------------------------------------------------------------
    # Authentification
    # ------------------------------------------------------------------
    def _authenticate(self):
        """Login via AppRole → obtient un token Vault."""
        self.client.auth.approle.login(
            role_id=self.role_id,
            secret_id=self.secret_id,
        )
        if not self.client.is_authenticated():
            raise RuntimeError("Échec authentification AppRole auprès de Vault")
        logger.info("✅ Authentifié auprès de Vault via AppRole")

    # ------------------------------------------------------------------
    # Credentials dynamiques PostgreSQL
    # ------------------------------------------------------------------
    def refresh_db_credentials(self):
        """Demande à Vault de générer un nouveau couple user/password PostgreSQL."""
        with self._lock:
            resp = self.client.secrets.database.generate_credentials(name=self.db_role)
            self._creds = {
                "username": resp["data"]["username"],
                "password": resp["data"]["password"],
            }
            self._lease_id = resp["lease_id"]
            self._lease_duration = resp["lease_duration"]
            logger.info(
                "🔑 Nouveaux credentials PostgreSQL générés : user=%s, TTL=%ds, lease=%s",
                self._creds["username"],
                self._lease_duration,
                self._lease_id,
            )
            return self._creds

    def get_credentials(self):
        """Retourne les credentials courants (utilisés à chaque connexion DB)."""
        with self._lock:
            if not self._creds:
                raise RuntimeError("Aucun credential Vault disponible")
            return dict(self._creds)

    def get_lease_info(self):
        """Info publique pour /vault/info (sans le password)."""
        with self._lock:
            return {
                "username": self._creds["username"] if self._creds else None,
                "lease_id": self._lease_id,
                "lease_duration_seconds": self._lease_duration,
                "vault_addr": self.vault_addr,
                "db_role": self.db_role,
            }

    # ------------------------------------------------------------------
    # Renouvellement de lease
    # ------------------------------------------------------------------
    def _renew_lease(self):
        """Renouvelle le lease courant. Retourne False si max_ttl atteint."""
        try:
            self.client.sys.renew_lease(lease_id=self._lease_id)
            logger.info("♻️  Lease renouvelé : %s", self._lease_id)
            return True
        except Exception as e:
            logger.warning("⏰ Renouvellement impossible (max_ttl ?) : %s", e)
            return False

    def _start_renewer(self):
        """Thread de fond : renouvelle le lease avant expiration."""
        def loop():
            while True:
                sleep_s = max(60, int(self._lease_duration * self.RENEW_RATIO))
                time.sleep(sleep_s)

                # Re-vérifier que le token Vault est toujours valide,
                # sinon se ré-authentifier
                if not self.client.is_authenticated():
                    logger.warning("Token Vault expiré, ré-authentification...")
                    self._authenticate()

                if not self._renew_lease():
                    # max_ttl atteint → on génère un tout nouveau couple
                    logger.info("🔄 Génération de nouveaux credentials...")
                    self.refresh_db_credentials()

        t = threading.Thread(target=loop, daemon=True, name="vault-lease-renewer")
        t.start()
        logger.info(
            "🕒 Thread de renouvellement démarré (renouvellement à ~%d%% du TTL)",
            int(self.RENEW_RATIO * 100),
        )


# ----------------------------------------------------------------------
# Singleton + chargement de la config (depuis fichier SOPS décrypté)
# ----------------------------------------------------------------------
_instance = None


def load_vault_config(path):
    """
    Charge la config AppRole depuis un fichier YAML décrypté.

    En prod, le fichier vault-credentials.enc.yaml est versionné dans Git
    (chiffré par SOPS+age), puis décrypté localement ou en CI/CD avant le
    démarrage du conteneur.
    """
    if not os.path.exists(path):
        raise FileNotFoundError(
            f"Fichier de credentials Vault introuvable : {path}\n"
            f"→ Avez-vous lancé `make vault-init` puis `make decrypt` ?"
        )
    with open(path) as f:
        cfg = yaml.safe_load(f)
    return cfg["vault"]


def init_vault(app):
    """Initialise le client Vault au démarrage de l'app Flask."""
    global _instance
    creds_path = os.getenv(
        "VAULT_CREDS_PATH",
        "/run/secrets/vault-credentials.yaml",
    )
    cfg = load_vault_config(creds_path)
    _instance = VaultClient(
        vault_addr=cfg["addr"],
        role_id=cfg["role_id"],
        secret_id=cfg["secret_id"],
        db_role=cfg.get("db_role", "flask-api-role"),
    )
    app.config["VAULT"] = _instance
    return _instance


def get_vault():
    """Accesseur du client Vault depuis n'importe où dans l'app."""
    if _instance is None:
        raise RuntimeError("Vault non initialisé : appelez init_vault() au démarrage")
    return _instance
