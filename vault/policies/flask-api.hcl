# Policy de l'AppRole flask-api : moindre privilège.
# Vault Agent gère lui-même renew-self / lease renewal, donc on autorise ces paths.

path "database/creds/flask-api-role" {
  capabilities = ["read"]
}

path "auth/token/renew-self" {
  capabilities = ["update"]
}

path "sys/leases/renew" {
  capabilities = ["update"]
}
