# Comprendre `agent.hcl`

Mini-doc qui explique le fichier de configuration de Vault Agent ligne par ligne,
pour des profils ops qui voient HCL pour la premiere fois.

---

## Qu'est-ce que HCL ?

HCL (HashiCorp Configuration Language) est le langage de config utilise par
Terraform, Vault, Nomad, Consul, Packer. Syntaxe :

```hcl
# Commentaire en ligne
cle = "valeur"               # chaine
nombre = 42                  # entier
booleen = true               # boolean

bloc "label1" {              # un bloc nomme
  sous_cle = "..."
}

bloc_avec_objet {            # un bloc qui contient un objet
  config = {
    cle1 = "..."
    cle2 = "..."
  }
}
```

Pas de virgules entre les cles, pas de point-virgule en fin de ligne. C'est volontaire.

---

## Le fichier complet, commente

### Bloc 1 - Options globales

```hcl
pid_file = "/tmp/agent.pid"
exit_after_auth = false
```

- `pid_file` : chemin du fichier ou Vault Agent ecrit son PID au demarrage. Utile pour
  envoyer des signaux (SIGHUP, SIGTERM) depuis un autre process. Optionnel.
- `exit_after_auth = false` : Vault Agent reste en vie apres le login pour
  continuer a renouveler le token et les templates. Si on mettait `true`, il
  s'authentifierait une fois puis s'arreterait (utile pour un init-container
  qui prepare les secrets puis laisse la main).

### Bloc 2 - `auto_auth` : comment Vault Agent s'authentifie

```hcl
auto_auth {
  method "approle" {
    config = {
      role_id_file_path   = "/vault/approle/role_id"
      secret_id_file_path = "/vault/approle/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }

  sink "file" {
    config = {
      path = "/tmp/vault-token"
    }
  }
}
```

`auto_auth` est LE coeur de Vault Agent. Sans ce bloc, l'agent ne sait pas comment
se logger.

#### Sous-bloc `method`

`method "approle"` : on utilise la methode d'authentification AppRole.
Alternatives possibles : `aws`, `azure`, `gcp`, `kubernetes`, `jwt`, `oidc`,
`cert`, `token`. Ces methodes correspondent aux `auth_methods` qu'on active
cote serveur Vault (`vault auth enable <method>`).

Dans le bloc `config`, on indique a Vault Agent OU lire les credentials AppRole :
- `role_id_file_path` : chemin du fichier qui contient le `role_id` (identifiant
  public, peu sensible)
- `secret_id_file_path` : chemin du fichier qui contient le `secret_id` (sensible,
  equivalent d'un mot de passe)
- `remove_secret_id_file_after_reading = false` : on garde le fichier secret_id
  sur disque. Si on mettait `true`, l'agent le supprimerait apres lecture
  (securite renforcee), MAIS il ne pourrait plus se re-authentifier apres un
  crash ou un redemarrage. A `false`, c'est plus simple pour le TP.

> Note : ces deux fichiers `role_id` et `secret_id` sont chiffres dans Git par
> SOPS (`secrets/role_id.enc` et `secrets/secret_id.enc`). C'est `make decrypt`
> qui les remet en clair sur le poste avant le `docker compose up`.

#### Sous-bloc `sink`

```hcl
sink "file" {
  config = {
    path = "/tmp/vault-token"
  }
}
```

Un sink est un endroit ou Vault Agent ecrit le token qu'il vient d'obtenir.
On peut definir plusieurs sinks (un fichier ET un socket Unix par exemple).
Le sink est utile pour :
- Debug (`docker compose exec vault-agent cat /tmp/vault-token`)
- Partager le token avec une autre app via volume monte
- Audit

Si on ne veut pas du tout exposer le token (cas de notre TP ou seul Vault Agent
en a besoin pour ses templates), on peut omettre le sink. Mais HCL exige au
moins un sink defini dans `auto_auth` historiquement, donc on en met un sur `/tmp`.

### Bloc 3 - `vault` : comment joindre le serveur

```hcl
vault {
  address = "http://vault:8200"
}
```

L'adresse du serveur Vault. Ici on resout `vault` via le DNS interne de Docker
Compose (chaque service est joignable par son nom de service).

Options qu'on ajouterait en production :
```hcl
vault {
  address     = "https://vault.example.com:8200"
  ca_cert     = "/etc/ssl/vault-ca.crt"
  client_cert = "/etc/ssl/agent.crt"
  client_key  = "/etc/ssl/agent.key"

  retry {
    num_retries = 5
  }
}
```

### Bloc 4 - `template` : ce que Vault Agent ecrit

```hcl
template {
  source      = "/vault/templates/db-creds.tpl"
  destination = "/shared/db.env"
  perms       = "0600"
}
```

C'est ici que la magie opere. Vault Agent va :

1. Lire le fichier source `/vault/templates/db-creds.tpl`
2. Resoudre les directives Vault dedans (ex. `{{ with secret "..." }}`)
3. Ecrire le resultat dans `/shared/db.env`
4. Surveiller le lease du secret et REECRIRE le fichier quand il faut renouveler

Options :
- `perms = "0600"` : permissions Unix du fichier ecrit (owner read/write seulement)
- `command = "..."` : commande a executer quand le fichier change (ex. envoyer un
  SIGHUP a l'app pour qu'elle relit sa config). Pas utilise ici car notre app
  relit le fichier a chaque connexion DB.
- `error_on_missing_key = true` : echoue plutot que d'ecrire un fichier vide si
  le secret n'existe pas. Recommande en prod.

On peut avoir PLUSIEURS blocs `template` pour ecrire plusieurs fichiers
(ex. un pour la DB, un pour Redis, un pour une API key externe).

---

## Le template `db-creds.tpl`

```hcl
{{ with secret "database/creds/flask-api-role" }}
DB_USER={{ .Data.username }}
DB_PASSWORD={{ .Data.password }}
DB_LEASE_ID={{ .LeaseID }}
DB_LEASE_DURATION={{ .LeaseDuration }}
{{ end }}
```

Syntaxe Go template (la meme que `consul-template`). Pas du HCL, du templating.

- `{{ with secret "..." }}` : lit le secret depuis Vault et stocke le resultat
  dans le contexte. Le bloc est evalue uniquement si le secret existe.
- `{{ .Data.username }}` : accede au champ `username` dans `Data` (la structure
  retournee par l'API Vault pour ce secret).
- `{{ .LeaseID }}` et `{{ .LeaseDuration }}` : metadonnees du lease, utiles pour
  l'observabilite.

Fonctions utiles dans les templates Vault Agent :
- `{{ secret "kv/data/myapp" }}` : lecture KV v2 (note le `data/` dans le path)
- `{{ secrets "kv/" }}` : liste les secrets sous un path
- `{{ env "MY_VAR" }}` : lit une variable d'environnement
- `{{ pkiCert "pki/issue/web" "common_name=app.example.com" }}` : genere un
  certificat TLS dynamiquement

---

## Que fait Vault Agent au demarrage (ordre des operations)

1. Lit `agent.hcl`
2. Lit `role_id` et `secret_id` depuis les fichiers configures
3. Envoie un POST `/v1/auth/approle/login` au serveur Vault
4. Recoit un token, l'ecrit dans le sink (`/tmp/vault-token`)
5. Lit le template source `db-creds.tpl`
6. Demande le secret `database/creds/flask-api-role` au serveur Vault
7. Vault genere un nouveau user PostgreSQL, retourne username/password/lease
8. Vault Agent ecrit `/shared/db.env` avec les valeurs resolues
9. Vault Agent dort jusqu'a ce que le lease soit a 2/3 de son TTL (config par defaut)
10. Au reveil : demande un renew du lease. Si refuse, refait l'etape 6.
11. Si le template change, reecrit `/shared/db.env` (atomique : ecrit dans un
    fichier temporaire, puis `rename`)

C'est cette boucle qui remplace tout le code Python multi-threade de la version dev.

---

## Pieges classiques

| Symptome dans les logs                              | Cause                                                | Solution                                          |
| --------------------------------------------------- | ---------------------------------------------------- | ------------------------------------------------- |
| `invalid role or secret ID`                         | role_id ou secret_id vide / mauvais                  | Verifier le contenu des fichiers (sans newline)   |
| `permission denied` lecture role_id                 | Mauvais owner cote conteneur                         | `chown` ou ajuster les permissions du volume      |
| `error reading secret: ... 403`                     | Policy AppRole sans `read` sur le path               | Ajouter le path dans `vault/policies/flask-api.hcl`|
| Le fichier destination ne s'ecrit pas               | Le secret n'existe pas / template invalide           | Tester avec `vault read database/creds/...` cote serveur |
| Vault Agent restart en boucle                       | `vault.address` mal configure ou Vault pas joignable | Verifier la resolution DNS et le reseau Docker    |

---

## Debug

```bash
# Voir les logs detailles
docker compose logs -f vault-agent

# Forcer un niveau de log debug
docker compose run --rm vault-agent vault agent -config=/vault/config/agent.hcl -log-level=debug

# Tester le template manuellement
docker compose exec vault-agent cat /shared/db.env

# Voir le token obtenu
docker compose exec vault-agent cat /tmp/vault-token
```

---

## Quand utiliser quoi

| Besoin                                                  | Outil                                  |
| ------------------------------------------------------- | -------------------------------------- |
| Une app qui lit ses secrets au demarrage uniquement     | `vault agent` avec `exit_after_auth=true` (init-container) |
| Une app qui doit avoir des creds toujours frais         | `vault agent` en sidecar (notre TP)    |
| Une app qui parle directement a l'API Vault             | Librairie cliente (hvac en Python)     |
| Plusieurs apps qui partagent les memes secrets          | `vault agent` en daemon systeme        |
| Kubernetes                                              | Vault Agent Injector + annotations     |

Dans 90% des cas en prod, c'est le sidecar (notre TP) ou l'injector K8s.
