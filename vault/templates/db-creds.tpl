{{ with secret "database/creds/flask-api-role" }}
DB_USER={{ .Data.username }}
DB_PASSWORD={{ .Data.password }}
DB_LEASE_ID={{ .LeaseID }}
DB_LEASE_DURATION={{ .LeaseDuration }}
{{ end }}
