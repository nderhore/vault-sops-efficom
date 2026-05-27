# =============================================================================
# Makefile — TP Vault Dynamic PostgreSQL + SOPS
# =============================================================================
.DEFAULT_GOAL := help
SHELL := /bin/bash

AGE_KEY_FILE ?= $(HOME)/.config/sops/age/keys.txt
SECRETS_PLAIN := secrets/vault-credentials.yaml
SECRETS_ENC   := secrets/vault-credentials.enc.yaml

help: ## Affiche cette aide
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

## ─── Setup initial ──────────────────────────────────────────────────────────

age-key: ## Génère une clé age (une fois par poste/CI)
	@mkdir -p $(dir $(AGE_KEY_FILE))
	@if [ -f $(AGE_KEY_FILE) ]; then \
		echo "Clé age existante : $(AGE_KEY_FILE)"; \
	else \
		age-keygen -o $(AGE_KEY_FILE); \
		echo "Nouvelle clé age générée."; \
		echo "→ Mettre la clé PUBLIQUE dans .sops.yaml (champ 'age:')"; \
		grep "public key:" $(AGE_KEY_FILE); \
	fi

env: ## Crée .env depuis .env.example
	@test -f .env || cp .env.example .env
	@echo "📝 .env créé. Éditer pour mettre tes vraies valeurs."

## ─── Lifecycle Vault + SOPS ─────────────────────────────────────────────────

vault-up: env ## Démarre uniquement Vault + DB + Redis (sans l'API)
	docker compose up -d vault db redis

vault-init: vault-up ## Configure Vault (engine DB + role + AppRole) → écrit le YAML en clair
	docker compose up vault-init
	@test -f $(SECRETS_PLAIN) && echo "$(SECRETS_PLAIN) généré (EN CLAIR)" \
	  || (echo "Échec : fichier non généré"; exit 1)
	@echo ""
	@echo "Lance maintenant 'make encrypt' pour chiffrer ce fichier avec SOPS."

encrypt: ## Chiffre secrets/vault-credentials.yaml avec SOPS+age
	@test -f $(SECRETS_PLAIN) || (echo "$(SECRETS_PLAIN) introuvable. Lance d'abord 'make vault-init'."; exit 1)
	sops -e $(SECRETS_PLAIN) > $(SECRETS_ENC)
	@shred -u $(SECRETS_PLAIN) 2>/dev/null || rm -f $(SECRETS_PLAIN)
	@echo "🔒 Fichier chiffré : $(SECRETS_ENC)"
	@echo "🗑️  Fichier en clair supprimé."
	@echo "→ git add $(SECRETS_ENC) && git commit"

decrypt: ## Déchiffre secrets/vault-credentials.enc.yaml en local (jamais commité)
	@test -f $(SECRETS_ENC) || (echo "$(SECRETS_ENC) introuvable."; exit 1)
	SOPS_AGE_KEY_FILE=$(AGE_KEY_FILE) sops -d $(SECRETS_ENC) > $(SECRETS_PLAIN)
	@chmod 600 $(SECRETS_PLAIN)
	@echo "Déchiffré : $(SECRETS_PLAIN) (chmod 600)"

edit: ## Édite le fichier chiffré (sops ouvre, déchiffre en mémoire, rechiffre à la sortie)
	SOPS_AGE_KEY_FILE=$(AGE_KEY_FILE) sops $(SECRETS_ENC)

## ─── Run / Stop ─────────────────────────────────────────────────────────────

up: decrypt ## Lance toute la stack (décrypte SOPS puis démarre l'API)
	docker compose up -d --build

down: ## Stoppe tout
	docker compose down

logs: ## Tail des logs
	docker compose logs -f api vault

ps: ## État des services
	docker compose ps

## ─── Démonstration / pédagogie ──────────────────────────────────────────────

demo: ## Démontre la rotation : appelle /vault/info plusieurs fois
	@echo "→ GET /vault/info (user PostgreSQL dynamique courant) :"
	@curl -s http://localhost:5001/vault/info | python3 -m json.tool
	@echo ""
	@echo "→ GET /health (vérifie connexion DB avec ces creds) :"
	@curl -s http://localhost:5001/health | python3 -m json.tool

show-creds: ## Affiche les users PostgreSQL créés par Vault (via psql)
	docker compose exec db psql -U flask_admin -d flask_db -c \
	  "SELECT rolname, rolvaliduntil FROM pg_roles WHERE rolname LIKE 'v-%' ORDER BY rolvaliduntil;"

scan: ## Scan Trivy de l'image API (slide 9)
	docker compose build api
	trivy image flask-api-tp-api:latest --severity HIGH,CRITICAL --exit-code 1

## ─── Cleanup ────────────────────────────────────────────────────────────────

clean: down ## Stoppe + supprime volumes + supprime secrets décryptés
	docker compose down -v
	rm -f $(SECRETS_PLAIN)

.PHONY: help age-key env vault-up vault-init encrypt decrypt edit up down logs ps demo show-creds scan clean
