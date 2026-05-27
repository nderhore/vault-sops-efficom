# =============================================================================
# Makefile - TP Vault Agent + SOPS
# =============================================================================
.DEFAULT_GOAL := help
SHELL := /bin/bash
AGE_KEY_FILE ?= $(HOME)/.config/sops/age/keys.txt

help:  ## Affiche cette aide
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

age-key:  ## Genere une cle age (une fois par poste)
	@mkdir -p $(dir $(AGE_KEY_FILE))
	@if [ -f $(AGE_KEY_FILE) ]; then \
		echo "Cle age deja existante : $(AGE_KEY_FILE)"; \
	else \
		age-keygen -o $(AGE_KEY_FILE); \
		echo "-> Mettre la cle publique ci-dessus dans .sops.yaml"; \
	fi
	@grep "public key:" $(AGE_KEY_FILE)

env:  ## Cree .env depuis .env.example
	@test -f .env || cp .env.example .env
	@echo ".env pret. Editer pour mettre un vrai POSTGRES_ADMIN_PASSWORD."

vault-init: env  ## Bootstrap Vault (engine DB + role + AppRole)
	docker compose up -d vault db redis
	docker compose up vault-init
	@sudo chown $$USER:$$USER secrets/role_id secrets/secret_id 2>/dev/null || true
	@test -f secrets/role_id && test -f secrets/secret_id \
		&& echo "OK : secrets/role_id et secrets/secret_id generes" \
		|| (echo "Echec : fichiers non generes" && exit 1)

encrypt:  ## Chiffre role_id et secret_id avec SOPS
	@test -f secrets/role_id   || (echo "Lance d'abord 'make vault-init'" && exit 1)
	@test -f secrets/secret_id || (echo "Lance d'abord 'make vault-init'" && exit 1)
	sops -e --input-type binary --output-type binary secrets/role_id   > secrets/role_id.enc
	sops -e --input-type binary --output-type binary secrets/secret_id > secrets/secret_id.enc
	shred -u secrets/role_id secrets/secret_id 2>/dev/null || rm -f secrets/role_id secrets/secret_id
	@echo "Chiffres : secrets/role_id.enc et secrets/secret_id.enc"
	@echo "-> git add secrets/*.enc && git commit"

decrypt:  ## Dechiffre les .enc pour que Vault Agent puisse les monter
	@test -f secrets/role_id.enc   || (echo "secrets/role_id.enc introuvable" && exit 1)
	@test -f secrets/secret_id.enc || (echo "secrets/secret_id.enc introuvable" && exit 1)
	SOPS_AGE_KEY_FILE=$(AGE_KEY_FILE) sops -d --input-type binary --output-type binary secrets/role_id.enc   > secrets/role_id
	SOPS_AGE_KEY_FILE=$(AGE_KEY_FILE) sops -d --input-type binary --output-type binary secrets/secret_id.enc > secrets/secret_id
	chmod 600 secrets/role_id secrets/secret_id
	@echo "Dechiffres : secrets/role_id, secrets/secret_id"

up: decrypt  ## Lance toute la stack
	docker compose up -d --build

down:  ## Stoppe la stack
	docker compose down

logs:  ## Tail des logs API + Vault Agent
	docker compose logs -f api vault-agent

ps:  ## Etat des services
	docker compose ps

demo:  ## Affiche le user PG dynamique courant
	@echo "--- /shared/db.env (ecrit par Vault Agent) ---"
	docker compose exec vault-agent cat /shared/db.env || true
	@echo ""
	@echo "--- GET /vault/info ---"
	curl -s http://localhost:5001/vault/info | python3 -m json.tool

show-creds:  ## Liste les users PG dynamiques cote Postgres
	docker compose exec db psql -U flask_admin -d flask_db -c \
		"SELECT rolname, rolvaliduntil FROM pg_roles WHERE rolname LIKE 'v-%' ORDER BY rolvaliduntil;"

clean: down  ## Reset complet (stop + volumes + creds en clair)
	docker compose down -v
	rm -f secrets/role_id secrets/secret_id

.PHONY: help age-key env vault-init encrypt decrypt up down logs ps demo show-creds clean
