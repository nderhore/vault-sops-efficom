# TP — Vault Dynamic PostgreSQL + SOPS

Solution du TP "Vault Dynamic PostgreSQL" (slide 10 du deck *Gestion des secrets*),
intégrant SOPS+age (slides 7-8) pour versionner les credentials AppRole dans Git
sans jamais les exposer en clair.

---

## Ce que résout cette solution

**Avant** (`.env` d'origine) :

```bash
DB_PASSWORD=supersecret123    # statique, partagé, jamais roté, commité dans Git
```

**Après** :

- Plus aucun `DB_PASSWORD` en variable d'environnement
- Vault génère un utilisateur PostgreSQL unique par instance d'app, TTL 1h
- Renouvellement automatique du lease à 75% du TTL (~45 min)
- `role_id` et `secret_id` AppRole chiffrés par SOPS+age, safe dans Git
- Diff Git lisible (les clés YAML restent en clair, seules les valeurs sont chiffrées)

---

## Architecture

```
                approle login         ┌───────────┐
   ┌────────────┐ ───────────────────►│           │
   │ Flask API  │                     │   Vault   │
   │            │◄────── token ───────│           │
   │   (hvac)   │                     │  engine:  │
   │            │  GET database/      │    DB     │
   │            │  creds/flask-api    │  role:    │
   │            │◄── user / password ─│   TTL 1h  │
   └─────┬──────┘                     └─────┬─────┘
         │                                  │ admin user
         │                                  ▼
         │ psql (creds dynamiques)    ┌──────────┐
         └───────────────────────────►│ Postgres │
                                      │ CREATE   │
                                      │  ROLE... │
                                      └──────────┘
```

### Flux SOPS

```
secrets/vault-credentials.yaml         (clair, jamais commité)
       |
       | sops -e (chiffre avec age public key)
       v
secrets/vault-credentials.enc.yaml     (chiffré, COMMITÉ dans Git)
       |
       | sops -d (déchiffre avec age private key locale ou en CI)
       v
secrets/vault-credentials.yaml         (clair, monté en volume read-only)
       |
       v
      App Flask -> init_vault()
```

---

## Prérequis

À installer une seule fois sur le poste.

### Linux (Debian/Ubuntu)

```bash
sudo apt update && sudo apt install -y age make

# sops n'est pas dans apt -- release GitHub
curl -fsSL -o /tmp/sops \
  https://github.com/getsops/sops/releases/download/v3.9.1/sops-v3.9.1.linux.amd64
sudo install /tmp/sops /usr/local/bin/sops
```

### macOS

```bash
brew install age sops
```

### Vérifications

```bash
docker compose version
age --version
sops --version
```

---

## Setup initial (une seule fois par poste)

```bash
cd flask-api-tp-solution

# 1. Générer la clé age
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt

# 2. Injecter la clé PUBLIQUE dans .sops.yaml
PUB_KEY=$(grep "public key:" ~/.config/sops/age/keys.txt | awk '{print $NF}')
sed -i "s|age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p|$PUB_KEY|g" .sops.yaml
# Sur macOS, utiliser : sed -i '' "s|...|...|g" .sops.yaml

# 3. Créer .env depuis le template
cp .env.example .env
$EDITOR .env
# -> Remplacer POSTGRES_ADMIN_PASSWORD=change-me-admin-password par une vraie valeur
```

---

## Bootstrap Vault (une seule fois par environnement)

C'est l'étape critique à exécuter AVANT le `docker compose up` complet. Sans elle,
le fichier `secrets/vault-credentials.yaml` n'existe pas et l'API plante au démarrage.

```bash
# A. Démarrer Vault + Postgres + Redis (sans l'API)
docker compose up -d vault db redis

# B. Vérifier que Vault est UP
docker compose logs vault | grep "Root Token"
# Attendu : Root Token: root-dev-token

# C. Lancer le job qui configure Vault
#    (active le moteur DB, crée le role dynamique, crée l'AppRole)
docker compose up vault-init
# Ce conteneur tourne, fait son travail, et s'arrête.
# Il a écrit secrets/vault-credentials.yaml (en clair, contient role_id + secret_id).

# D. Vérifier le fichier généré
cat secrets/vault-credentials.yaml
# Si le fichier appartient à root (le conteneur tournait en root) :
sudo chown $USER:$USER secrets/vault-credentials.yaml

# E. Chiffrer avec SOPS
sops -e secrets/vault-credentials.yaml > secrets/vault-credentials.enc.yaml
shred -u secrets/vault-credentials.yaml   # ou rm si shred indisponible

# F. Commit dans Git (c'est tout le point de SOPS : le .enc.yaml est versionné)
git add secrets/vault-credentials.enc.yaml .sops.yaml
git commit -m "feat(secrets): vault AppRole creds chiffrés avec SOPS+age"
```

---

## Run quotidien

À répéter à chaque démarrage de la stack.

```bash
# A. Re-déchiffrer pour que l'API ait son fichier monté en volume
export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt
sops -d secrets/vault-credentials.enc.yaml > secrets/vault-credentials.yaml
chmod 600 secrets/vault-credentials.yaml

# B. Démarrer toute la stack
docker compose up -d --build

# C. Suivre les logs de l'API
docker compose logs -f api
```

Sortie attendue dans les logs :

```
Authentifié auprès de Vault via AppRole
Nouveaux credentials PostgreSQL générés : user=v-approle-flask-ap-aB3xY9..., TTL=3600s
Thread de renouvellement démarré (renouvellement à ~75% du TTL)
```

---

## Tester que tout fonctionne

```bash
# Initialiser la table users
curl -X POST http://localhost:5001/init

# Voir l'utilisateur PostgreSQL dynamique généré par Vault
curl -s http://localhost:5001/vault/info | jq
# Réponse :
# {
#   "username": "v-approle-flask-ap-aB3xY9...",
#   "lease_duration_seconds": 3600,
#   "lease_id": "database/creds/flask-api-role/...",
#   "vault_addr": "http://vault:8200",
#   "db_role": "flask-api-role"
# }

# Healthcheck (vérifie que les creds dynamiques fonctionnent réellement)
curl -s http://localhost:5001/health | jq

# Vérifier côté Postgres que le user existe avec son expiration
docker compose exec db psql -U flask_admin -d flask_db \
  -c "SELECT rolname, rolvaliduntil FROM pg_roles WHERE rolname LIKE 'v-%';"

# Créer un utilisateur via l'API (utilise les creds Vault sous le capot)
curl -X POST http://localhost:5001/users \
  -H "Content-Type: application/json" \
  -d '{"name":"Nathan","email":"nathan@derhore.fr"}'

# Lister les utilisateurs (avec cache Redis)
curl -s http://localhost:5001/users | jq
```

---

## Reset complet

```bash
docker compose down -v                            # stop + supprime les volumes
rm -f secrets/vault-credentials.yaml              # supprime le fichier décrypté
# Repartir ensuite de l'étape "Bootstrap Vault"
# Le .enc.yaml est toujours là, mais les valeurs dedans correspondent à
# l'ancienne instance Vault -> il faut regénérer un nouveau couple
# role_id/secret_id puisque Vault dev est en mémoire.
```

---

## Variante avec Makefile (raccourci)

Toutes les commandes ci-dessus sont disponibles dans le `Makefile` :

```bash
make age-key      # Génère la clé age (une fois)
# Éditer .sops.yaml (clé publique) et .env (mot de passe admin)
make vault-init   # Démarre Vault et le configure
make encrypt      # Chiffre vault-credentials.yaml avec SOPS
make up           # Décrypte + lance toute la stack
make demo         # Tests via curl
make show-creds   # Affiche les users PostgreSQL dynamiques (via psql)
make logs         # Tail des logs API + Vault
make down         # Stoppe la stack (conserve les volumes)
make clean        # Reset complet (stop + suppression des volumes + secrets clair)
```

---

## Pièges classiques

| Erreur                                                  | Cause                                       | Solution                                              |
| ------------------------------------------------------- | ------------------------------------------- | ----------------------------------------------------- |
| `connection refused` sur `vault-init`                   | Vault pas encore prêt                       | `docker compose up -d vault && sleep 5` avant         |
| `secrets/vault-credentials.yaml: permission denied`     | Conteneur a écrit en root                   | `sudo chown $USER:$USER secrets/*.yaml`               |
| `sops: no master keys found`                            | `SOPS_AGE_KEY_FILE` pas exporté             | `export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt`|
| API redémarre en boucle au start                        | `vault-credentials.yaml` manquant           | Refaire l'étape A du Run quotidien                    |
| `pg_isready` ne passe jamais                            | Mauvais `POSTGRES_ADMIN_USER` dans `.env`   | Doit matcher entre `.env` et `docker-compose.yml`     |
| `permission denied` sur `auth/approle/login`            | Policy mal liée à l'AppRole                 | `vault read auth/approle/role/flask-api`              |
| `Fichier de credentials Vault introuvable`              | SOPS pas déchiffré                          | Refaire l'étape A du Run quotidien                    |

---

## Détail des 4 étapes du TP (slide 10)

| Étape                  | Fichier                            | Commande / mécanisme                                       |
| ---------------------- | ---------------------------------- | ---------------------------------------------------------- |
| 1. Configure DB Engine | `vault/init-vault.sh` (l. 26-32)   | `vault write database/config/flask-postgres ...`           |
| 2. Create Role         | `vault/init-vault.sh` (l. 38-46)   | `vault write database/roles/flask-api-role ...`            |
| 3. App demande creds   | `app/vault_client.py`              | `client.secrets.database.generate_credentials(...)`        |
| 4. Vault crée le user  | (automatique côté Vault)           | `creation_statements` -> `CREATE ROLE ... VALID UNTIL ...` |

### TTL et renouvellement

- `default_ttl=1h` : le user PostgreSQL vit 1h maximum
- `max_ttl=24h` : possibilité de renouveler le lease jusqu'à 24h cumulées
- Le thread `vault-lease-renewer` dans l'app appelle `sys/leases/renew` toutes les ~45 min
- Si `max_ttl` est atteint, l'app demande automatiquement de nouveaux credentials

---

## Pourquoi SOPS en plus de Vault

- **Vault** gère les secrets dynamiques au runtime (le password DB change)
- **SOPS** gère les secrets statiques versionnés (`role_id` et `secret_id` AppRole)

Pourquoi pas tout dans Vault ? Parce qu'il faut bien bootstrap l'authentification.
Quelque part, l'app doit savoir *comment* parler à Vault. C'est ce minimum qui est
chiffré dans SOPS.

C'est le pattern recommandé : SOPS chiffre les credentials de bootstrap, Vault
gère les secrets opérationnels.

---

## Structure du projet

```
flask-api-tp-solution/
├── .env.example                    Variables non-secrètes (template)
├── .gitignore                      Ignore .env, secrets en clair, clés age
├── .sops.yaml                      Configuration SOPS (age public key + regex)
├── Makefile                        Orchestration des commandes
├── Dockerfile                      Inchangé par rapport à l'original
├── docker-compose.yml              Stack complète (+ vault + vault-init)
├── requirements.txt                + hvac, PyYAML
├── README.md                       Ce fichier
├── app/
│   ├── __init__.py                 Bootstrap init_vault() au démarrage
│   ├── config.py                   get_db_connection() lit les creds Vault
│   ├── vault_client.py             Client AppRole + thread de renewal
│   ├── models.py                   Inchangé (utilise config.get_db_connection)
│   └── routes.py                   + endpoint GET /vault/info
├── vault/
│   ├── init-vault.sh               Bootstrap des 4 étapes du TP
│   └── policies/
│       └── flask-api.hcl           Policy AppRole (moindre privilège)
└── secrets/
    ├── vault-credentials.enc.yaml         Commit dans Git (chiffré)
    └── vault-credentials.enc.yaml.example Exemple de format
```

---

## Best practices (slide 11)

- Rotation automatique : TTL 1h sur les creds DB
- TTL court pour secrets dynamiques : 1h (default) / 24h (max)
- Audit logging : activable avec `vault audit enable file file_path=/vault/audit.log` en prod
- CI/CD masked : `SOPS_AGE_KEY` à passer en variable masquée GitLab CI
- Scan Trivy : à intégrer dans le pipeline avant push de l'image

---

## Notes pour la production

Cette configuration est volontairement simplifiée pour le TP (`vault server -dev`).
En production :

- Cluster Vault Raft 3+ noeuds (et non mode dev en mémoire)
- Auto-unseal via KMS (AWS KMS, GCP KMS, Azure Key Vault, ou Transit)
- Audit logs activés (`vault audit enable file` ou `socket`)
- TLS activé sur l'API Vault (pas d'`http://`)
- Root token révoqué après bootstrap, remplacé par des tokens orphelins ou OIDC
- Secret backend pour la clé age elle-même (Vault Transit ou KMS), pas un fichier sur disque
