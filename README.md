# TP - Vault Agent + SOPS (version ops)

Solution du TP "Vault Dynamic PostgreSQL" (slide 10), version simplifiee
pour des profils ops. Le code Python est volontairement minimaliste : toute
la logique d'auth Vault, de renouvellement et de rotation est gere par le
binaire **Vault Agent** (sidecar), pas par du code custom.

---

## Le principe en une image

```
                                       ┌──────────────┐
                                       │    Vault     │
                                       │  DB engine   │
                                       │  TTL 1h      │
                                       └──────┬───────┘
                                              │ AppRole login
                                              │ + renew automatique
                                              ▼
   ┌──────────────────┐   ecrit    ┌─────────────────┐
   │  Vault Agent     │──────────► │  /shared/db.env │
   │  (sidecar)       │            │  DB_USER=...    │
   │                  │            │  DB_PASSWORD=...│
   └──────────────────┘            └────────┬────────┘
                                            │ lecture fichier
                                            ▼
                                   ┌─────────────────┐
                                   │   Flask API     │
                                   │   open(file)    │
                                   └─────────────────┘
```

**SOPS** intervient pour chiffrer dans Git les deux fichiers `role_id` et
`secret_id` dont Vault Agent a besoin pour s'authentifier au demarrage.

---

## Pourquoi cette version est plus simple

| Aspect                      | Version "dev" (hvac)              | Version "ops" (Vault Agent)    |
| --------------------------- | --------------------------------- | ------------------------------ |
| Auth Vault                  | Code Python (`hvac.login`)        | Binaire `vault agent`          |
| Renouvellement du token     | Thread Python                     | Vault Agent (auto)             |
| Rotation des creds DB       | Thread Python avec lock           | Vault Agent (auto)             |
| Librairie Python ajoutee    | `hvac`, `PyYAML`                  | Aucune                         |
| Code dans l'app             | Classe `VaultClient` + singleton  | 8 lignes : lit un fichier      |
| Ce que l'apprenant maitrise | Python multi-threading            | Config HCL + volumes Docker    |

---

## Composants

- **Vault** : serveur en mode dev
- **vault-init** : job one-shot, configure Vault (engine DB + role + AppRole)
- **vault-agent** : sidecar, gere l'authentification et ecrit `/shared/db.env`
- **api** : Flask, lit `/shared/db.env`
- **db** : PostgreSQL
- **redis** : cache
- **SOPS+age** : chiffre `role_id` et `secret_id` pour les versionner dans Git

---

## Prerequis

```bash
# Linux (Debian/Ubuntu)
sudo apt install -y age make
curl -fsSL -o /tmp/sops https://github.com/getsops/sops/releases/download/v3.9.1/sops-v3.9.1.linux.amd64
sudo install /tmp/sops /usr/local/bin/sops

# macOS
brew install age sops

# Verifications
docker compose version && age --version && sops --version
```

---

## Setup initial (une fois par poste)

```bash
cd flask-api-tp-simple

# 1. Generer la cle age
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt

# 2. Injecter la cle publique dans .sops.yaml
PUB_KEY=$(grep "public key:" ~/.config/sops/age/keys.txt | awk '{print $NF}')
sed -i "s|age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p|$PUB_KEY|g" .sops.yaml
# Sur macOS : sed -i '' "s|...|...|g" .sops.yaml

# 3. Creer .env
cp .env.example .env
$EDITOR .env   # remplacer POSTGRES_ADMIN_PASSWORD
```

---

## Bootstrap Vault (une fois par environnement)

A faire AVANT le run complet.

```bash
# A. Demarre Vault + Postgres + Redis, puis configure Vault.
#    Genere secrets/role_id et secrets/secret_id (en clair).
docker compose up -d vault db redis
docker compose up vault-init

# B. Au besoin, prendre la main sur les fichiers crees par le conteneur (root)
sudo chown $USER:$USER secrets/role_id secrets/secret_id

# C. Chiffrer avec SOPS, puis supprimer les fichiers en clair
sops -e --input-type binary --output-type binary secrets/role_id   > secrets/role_id.enc
sops -e --input-type binary --output-type binary secrets/secret_id > secrets/secret_id.enc
shred -u secrets/role_id secrets/secret_id

# D. Commit dans Git
git add secrets/role_id.enc secrets/secret_id.enc .sops.yaml
git commit -m "feat: bootstrap secrets AppRole chiffres SOPS"
```

---

## Run quotidien

```bash
# A. Dechiffrer les fichiers AppRole pour que Vault Agent puisse les monter
export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt
sops -d --input-type binary --output-type binary secrets/role_id.enc   > secrets/role_id
sops -d --input-type binary --output-type binary secrets/secret_id.enc > secrets/secret_id
chmod 600 secrets/role_id secrets/secret_id

# B. Lancer toute la stack
docker compose up -d --build

# C. Suivre les logs
docker compose logs -f api vault-agent
```

Dans les logs de `vault-agent`, on doit voir :

```
auth handler: starting auth handler
auth handler: authenticating
auth handler: authentication successful, sending token to sinks
template server: starting
(template) rendered "/shared/db.env"
```

---

## Tester

```bash
# Voir ce que Vault Agent a ecrit (vu de l'interieur de l'agent)
docker compose exec vault-agent cat /shared/db.env
# DB_USER=v-approle-flask-ap-aB3xY9...
# DB_PASSWORD=...
# DB_LEASE_ID=database/creds/flask-api-role/...
# DB_LEASE_DURATION=3600

# Endpoint pedagogique de l'API
curl -s http://localhost:5001/vault/info | jq

# Initialiser la table et creer un user
curl -X POST http://localhost:5001/init
curl -X POST http://localhost:5001/users \
  -H "Content-Type: application/json" \
  -d '{"name":"Nathan","email":"nathan@derhore.fr"}'

# Voir cote Postgres tous les users dynamiques crees par Vault
docker compose exec db psql -U flask_admin -d flask_db \
  -c "SELECT rolname, rolvaliduntil FROM pg_roles WHERE rolname LIKE 'v-%';"
```

---

## Reset

```bash
docker compose down -v
rm -f secrets/role_id secrets/secret_id
# Repartir au bootstrap Vault (les fichiers .enc sont obsoletes : Vault dev est en RAM)
```

---

## Variante Makefile

```bash
make age-key      # genere la cle (une fois)
make vault-init   # bootstrap Vault
make encrypt      # chiffre avec SOPS
make up           # decrypt + run
make demo         # affiche les creds dynamiques courants
make show-creds   # liste les users PG dynamiques
make logs         # tail des logs
make clean        # reset
```

---

## Structure du projet

```
flask-api-tp-simple/
├── .env.example
├── .gitignore
├── .sops.yaml                  Cle publique age + regles de chiffrement
├── Dockerfile
├── docker-compose.yml          + vault, vault-init, vault-agent (sidecar)
├── Makefile
├── README.md                   Ce fichier
├── requirements.txt            flask, psycopg2, redis, requests (RIEN d'autre)
├── app/
│   ├── __init__.py             20 lignes
│   ├── config.py               read_db_creds() : 10 lignes de lecture de fichier
│   ├── models.py               inchange (CRUD users)
│   └── routes.py               + GET /vault/info
├── vault/
│   ├── agent.hcl               Config Vault Agent (auto_auth + template)
│   ├── init-vault.sh           Bootstrap (4 etapes du TP)
│   ├── policies/
│   │   └── flask-api.hcl       Policy AppRole
│   └── templates/
│       └── db-creds.tpl        Template -> /shared/db.env
└── secrets/
    ├── role_id.enc             Chiffre SOPS+age, commit Git
    └── secret_id.enc           Chiffre SOPS+age, commit Git
```

---

## Ce qu'il faut retenir pour des ops

1. **Vault Agent fait tout le boulot**. C'est un binaire HashiCorp avec une config HCL.
2. L'app **n'a aucune connaissance de Vault**. Elle lit juste un fichier `.env`.
3. **SOPS** est independant de Vault : il chiffre ce qui doit etre dans Git de toute facon
   (ici les credentials AppRole de bootstrap).
4. Le pattern "sidecar qui ecrit dans un volume partage" est exactement ce qu'on retrouve
   en Kubernetes avec le **Vault Agent Injector**.

---

## Pieges classiques

| Erreur                                        | Cause                                      | Solution                                          |
| --------------------------------------------- | ------------------------------------------ | ------------------------------------------------- |
| `permission denied` sur `secrets/role_id`     | Fichier cree par root dans le conteneur    | `sudo chown $USER:$USER secrets/*`                |
| `vault-agent: invalid role or secret ID`      | Fichier role_id/secret_id vide ou mauvais  | Refaire le bootstrap                              |
| `/shared/db.env` n'existe pas dans l'API      | Vault Agent pas demarre / n'a pas ecrit    | `docker compose logs vault-agent`                 |
| `sops: no master keys found`                  | `SOPS_AGE_KEY_FILE` non exporte            | `export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt` |
| Template `db-creds.tpl` ne s'evalue pas       | Policy AppRole sans `read` sur le path     | Verifier `vault/policies/flask-api.hcl`           |

---

## Pour aller plus loin

- **Notification de rechargement** : Vault Agent peut executer une commande quand le
  template change (option `command` dans la section `template`). Utile pour notifier
  un app qui ne relit pas le fichier a chaque requete.
- **Vault Agent Injector (Kubernetes)** : exactement le meme pattern, mais le sidecar
  est injecte automatiquement par un mutating webhook.
- **Production** : remplacer `vault server -dev` par un cluster Raft 3 nodes avec
  auto-unseal (KMS), TLS, audit logs.
