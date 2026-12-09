# shellcheck shell=bash
# n8n.
#
# n8n shows an owner setup page to the first visitor. The script makes the
# owner with the same call that page sends (POST /rest/owner/setup, no login
# needed, refused once an owner exists) while n8n is on 127.0.0.1 only. n8n
# 2.17 and later can also take the owner from N8N_INSTANCE_OWNER_* variables,
# but that locks the owner's own e-mail and password in the n8n settings, so
# it is not used.

# $1: the port, $2: the e-mail, $3: the password. Prints the HTTP status;
# the answer is in $STATE_DIR/owner-setup.json.
n8n_owner() {
  printf '{"email":"%s","firstName":"Admin","lastName":"User","password":"%s"}' "$2" "$3" |
    curl -s -o "$STATE_DIR/owner-setup.json" -w '%{http_code}' --max-time 20 -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$1/rest/owner/setup"
}

install_n8n() {
  ensure_docker
  local port url key env email pass code login _
  if [ -n "$APP_DOMAIN" ]; then
    choose_port 8084
    port="$APP_PORT"
    url="https://$APP_DOMAIN"
    env="      N8N_HOST: \"$APP_DOMAIN\"
      N8N_PROTOCOL: https
      N8N_PROXY_HOPS: \"1\"
      WEBHOOK_URL: \"https://$APP_DOMAIN/\""
  else
    choose_port 5678
    port="$APP_PORT"
    url="$(url_for http "$port")"
    env="      N8N_SECURE_COOKIE: \"false\"
      WEBHOOK_URL: \"$url/\""
  fi
  need_port "$port" tcp "$PROJECT"
  step 40 "Preparing n8n"
  key="$(secret encryption 48)"
  pass="$(strong_secret owner 24)"
  email="${APP_EMAIL:-admin@example.com}"
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  n8n:
    image: docker.n8n.io/n8nio/n8n:latest
    container_name: velo-n8n
    restart: unless-stopped
    ports:
      - "127.0.0.1:$port:5678"
    environment:
      N8N_ENCRYPTION_KEY: "$key"
      N8N_RUNNERS_ENABLED: "true"
      GENERIC_TIMEZONE: UTC
$env
    volumes:
      - data:/home/node/.n8n
volumes:
  data: {}
EOF
  compose_up "$APP_DIR" 60 "Starting n8n"
  step 75 "Waiting for n8n to answer"
  wait_http "http://127.0.0.1:$port/" 300 || fail "n8n did not start in time. See: docker logs velo-n8n"
  step 80 "Creating your owner account"
  code=""
  for _ in $(seq 1 20); do
    code="$(n8n_owner "$port" "$email" "$pass" || true)"
    case "$code" in 200|400) break ;; esac
    sleep 5
  done
  if [ "$code" = 200 ]; then
    touch "$APP_DIR/.secrets/owner-created"
  elif [ "$code" != 400 ] || ! grep -qi "already setup" "$STATE_DIR/owner-setup.json" 2>/dev/null; then
    echo "n8n owner setup: HTTP $code $(head -c 300 "$STATE_DIR/owner-setup.json" 2>/dev/null || true)" >&2
    fail "n8n is installed, but its owner account could not be created, so it stays private for now (not reachable from the internet). Run the same command again."
  fi
  rm -f "$STATE_DIR/owner-setup.json"
  if [ -n "$APP_DOMAIN" ]; then use_domain "$port"; else go_public "$port" http; fi
  if [ -f "$APP_DIR/.secrets/owner-created" ]; then
    login="E-mail:    $email
Password:  $pass

You can change both in n8n under Settings, Personal."
  else
    login="Login:     your owner account was made on an earlier install: sign in with the e-mail and password chosen then."
  fi
  write_info <<EOF
Open:      $url/
$login

Key:       the encryption key of your saved credentials is in $APP_DIR/.secrets/encryption (keep a copy)
Files:     $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
