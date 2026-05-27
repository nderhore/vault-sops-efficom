#!/bin/sh
# =============================================================================
# Bootstrap Vault : reproduit les 4 étapes du TP (slide 10)
#   1. Configure DB Engine     → connexion admin à PostgreSQL
#   2. Create Role             → TTL 1h, SQL template
#   3. (App demandera ses creds dynamiquement)
#   4. (Vault créera un user PostgreSQL unique)
#
# Pré-requis : Vault démarré, PostgreSQL démarré, $VAULT_TOKEN défini (root token dev).
# Idempotent : peut être relancé sans casser l'état.
# =============================================================================
set -e

: "${VAULT_ADDR:=http://vault:8200}"
: "${VAULT_TOKEN:?VAULT_TOKEN requis (root token en mode dev)}"
: "${POSTGRES_ADMIN_USER:=flask_admin}"
: "${POSTGRES_ADMIN_PASSWORD:?POSTGRES_ADMIN_PASSWORD requis}"
: "${POSTGRES_HOST:=db}"
: "${POSTGRES_DB:=flask_db}"

export VAULT_ADDR VAULT_TOKEN

echo "⏳ Attente de Vault sur $VAULT_ADDR ..."
until vault status > /dev/null 2>&1; do sleep 1; done
echo "✅ Vault est UP"

# -----------------------------------------------------------------------------
# 1. Database secrets engine
# -----------------------------------------------------------------------------
echo "📦 [1/6] Activation du moteur 'database'..."
vault secrets enable -path=database database 2>/dev/null || \
  echo "   (déjà activé)"

echo "🔌 [2/6] Configuration de la connexion PostgreSQL..."
vault write database/config/flask-postgres \
  plugin_name=postgresql-database-plugin \
  allowed_roles="flask-api-role" \
  connection_url="postgresql://{{username}}:{{password}}@${POSTGRES_HOST}:5432/${POSTGRES_DB}?sslmode=disable" \
  username="${POSTGRES_ADMIN_USER}" \
  password="${POSTGRES_ADMIN_PASSWORD}"

# -----------------------------------------------------------------------------
# 2. Dynamic role (TTL 1h)
# -----------------------------------------------------------------------------
echo "🎭 [3/6] Création du rôle dynamique 'flask-api-role' (TTL 1h)..."
vault write database/roles/flask-api-role \
  db_name=flask-postgres \
  creation_statements='CREATE ROLE "{{name}}" WITH LOGIN PASSWORD '"'"'{{password}}'"'"' VALID UNTIL '"'"'{{expiration}}'"'"'; GRANT ALL PRIVILEGES ON DATABASE '"${POSTGRES_DB}"' TO "{{name}}"; GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO "{{name}}"; GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO "{{name}}"; ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO "{{name}}";' \
  revocation_statements='REASSIGN OWNED BY "{{name}}" TO '"${POSTGRES_ADMIN_USER}"'; DROP OWNED BY "{{name}}"; DROP ROLE IF EXISTS "{{name}}";' \
  default_ttl="1h" \
  max_ttl="24h"

# -----------------------------------------------------------------------------
# 3. AppRole auth pour l'app Flask
# -----------------------------------------------------------------------------
echo "🔐 [4/6] Activation de l'auth AppRole..."
vault auth enable approle 2>/dev/null || echo "   (déjà activée)"

echo "📜 [5/6] Écriture de la policy 'flask-api'..."
vault policy write flask-api /vault/policies/flask-api.hcl

echo "🆔 [6/6] Création de l'AppRole 'flask-api'..."
vault write auth/approle/role/flask-api \
  token_policies="flask-api" \
  token_ttl=1h \
  token_max_ttl=4h \
  secret_id_ttl=0 \
  secret_id_num_uses=0

# -----------------------------------------------------------------------------
# Sortie : role_id + secret_id → fichier à chiffrer avec SOPS
# -----------------------------------------------------------------------------
ROLE_ID=$(vault read -field=role_id auth/approle/role/flask-api/role-id)
SECRET_ID=$(vault write -f -field=secret_id auth/approle/role/flask-api/secret-id)

mkdir -p /workspace/secrets
cat > /workspace/secrets/vault-credentials.yaml <<YAML
# ⚠️ FICHIER EN CLAIR — À CHIFFRER IMMÉDIATEMENT AVEC SOPS
# Commande : sops -e -i secrets/vault-credentials.yaml \
#                   && mv secrets/vault-credentials.yaml secrets/vault-credentials.enc.yaml
vault:
  addr: http://vault:8200
  role_id: ${ROLE_ID}
  secret_id: ${SECRET_ID}
  db_role: flask-api-role
YAML

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "✅ Vault initialisé."
echo "   role_id   = ${ROLE_ID}"
echo "   secret_id = ${SECRET_ID}"
echo ""
echo "📝 Fichier écrit : secrets/vault-credentials.yaml"
echo "🔒 Étape suivante : 'make encrypt' pour le chiffrer avec SOPS"
echo "════════════════════════════════════════════════════════════════"
