# Policy associée à l'AppRole "flask-api"
# Principe du moindre privilège : l'app ne peut QUE lire ses creds DB
# et renouveler ses propres leases.

# Lecture des credentials PostgreSQL dynamiques
path "database/creds/flask-api-role" {
  capabilities = ["read"]
}

# Renouvellement du token AppRole
path "auth/token/renew-self" {
  capabilities = ["update"]
}

# Renouvellement / révocation des leases (creds DB)
path "sys/leases/renew" {
  capabilities = ["update"]
}

path "sys/leases/revoke" {
  capabilities = ["update"]
}
