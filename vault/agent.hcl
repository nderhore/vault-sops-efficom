# =============================================================================
# Vault Agent : sidecar qui s'authentifie tout seul et écrit les creds DB
# dans un fichier partagé avec l'API.
#
# Responsabilités (toutes gérées par le binaire vault, AUCUN code custom) :
#   - Login AppRole automatique au démarrage
#   - Renouvellement du token Vault avant expiration
#   - Lecture du secret database/creds/flask-api-role
#   - Renouvellement du lease ou régénération si expiration atteinte
#   - Réécriture atomique du fichier /shared/db.env quand les creds changent
# =============================================================================

pid_file = "/tmp/agent.pid"

# Pas de exit_after_auth : le sidecar tourne en permanence pour renouveler
exit_after_auth = false

# Méthode d'authentification : AppRole
auto_auth {
  method "approle" {
    config = {
      role_id_file_path   = "/vault/approle/role_id"
      secret_id_file_path = "/vault/approle/secret_id"

      # On garde le secret_id sur disque, sinon impossible de re-login après crash
      remove_secret_id_file_after_reading = false
    }
  }

  # Le token obtenu est aussi écrit ici (pratique pour debug)
  sink "file" {
    config = {
      path = "/tmp/vault-token"
    }
  }
}

# Adresse du serveur Vault
vault {
  address = "http://vault:8200"
}

# Template : génère /shared/db.env à partir du secret PostgreSQL dynamique
template {
  source      = "/vault/templates/db-creds.tpl"
  destination = "/shared/db.env"
  perms       = "0600"

  # Si tu voulais notifier l'app d'un changement, tu pourrais ajouter :
  # command = "sh -c 'echo reload > /shared/reload'"
}
