#!/bin/sh
# =============================================================================
# Bootstrap Vault : reproduit les 4 étapes du TP (slide 10)
#   1. Configure DB Engine     -> connexion admin a PostgreSQL
#   2. Create Role             -> TTL 1h
#   3. Enable AppRole          -> pour que Vault Agent s'authentifie
#   4. Ecrit role_id et secret_id dans deux fichiers (consommables par l'agent)
# =============================================================================
set -e

: "${VAULT_ADDR:=http://vault:8200}"
: "${VAULT_TOKEN:?VAULT_TOKEN requis}"
: "${POSTGRES_ADMIN_USER:=flask_admin}"
: "${POSTGRES_ADMIN_PASSWORD:?POSTGRES_ADMIN_PASSWORD requis}"
: "${POSTGRES_HOST:=db}"
: "${POSTGRES_DB:=flask_db}"

export VAULT_ADDR VAULT_TOKEN

echo "Attente de Vault sur $VAULT_ADDR ..."
until vault status > /dev/null 2>&1; do sleep 1; done
echo "Vault est UP"

echo "[1/4] Activation du moteur database..."
vault secrets enable -path=database database 2>/dev/null || echo "  (deja active)"

echo "[2/4] Configuration de la connexion PostgreSQL..."
vault write database/config/flask-postgres \
  plugin_name=postgresql-database-plugin \
  allowed_roles="flask-api-role" \
  connection_url="postgresql://{{username}}:{{password}}@${POSTGRES_HOST}:5432/${POSTGRES_DB}?sslmode=disable" \
  username="${POSTGRES_ADMIN_USER}" \
  password="${POSTGRES_ADMIN_PASSWORD}"

echo "[3/4] Creation du role dynamique flask-api-role (TTL 1h)..."
vault write database/roles/flask-api-role \
  db_name=flask-postgres \
  creation_statements='CREATE ROLE "{{name}}" WITH LOGIN PASSWORD '"'"'{{password}}'"'"' VALID UNTIL '"'"'{{expiration}}'"'"'; GRANT ALL PRIVILEGES ON DATABASE '"${POSTGRES_DB}"' TO "{{name}}"; GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO "{{name}}"; GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO "{{name}}"; ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO "{{name}}";' \
  revocation_statements='REASSIGN OWNED BY "{{name}}" TO '"${POSTGRES_ADMIN_USER}"'; DROP OWNED BY "{{name}}"; DROP ROLE IF EXISTS "{{name}}";' \
  default_ttl="1h" \
  max_ttl="24h"

echo "[4/4] AppRole + policy..."
vault auth enable approle 2>/dev/null || echo "  (deja active)"
vault policy write flask-api /vault/policies/flask-api.hcl
vault write auth/approle/role/flask-api \
  token_policies="flask-api" \
  token_ttl=1h \
  token_max_ttl=4h \
  secret_id_ttl=0

ROLE_ID=$(vault read -field=role_id auth/approle/role/flask-api/role-id)
SECRET_ID=$(vault write -f -field=secret_id auth/approle/role/flask-api/secret-id)

# IMPORTANT : on ecrit chaque ID dans son propre fichier
# (Vault Agent attend des fichiers separes, pas un YAML).
mkdir -p /workspace/secrets
printf "%s" "${ROLE_ID}"   > /workspace/secrets/role_id
printf "%s" "${SECRET_ID}" > /workspace/secrets/secret_id

echo ""
echo "============================================================"
echo "Vault initialise."
echo "  Fichiers ecrits :"
echo "    secrets/role_id"
echo "    secrets/secret_id"
echo ""
echo "Etape suivante : 'make encrypt' pour chiffrer avec SOPS."
echo "============================================================"
