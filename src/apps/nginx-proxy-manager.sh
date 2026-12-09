# shellcheck shell=bash
# Nginx Proxy Manager. Takes ports 80 and 443 for the sites it serves; its
# admin page is on port 81 (or --port).
#
# Recent images have no default login: without INITIAL_ADMIN_EMAIL and
# INITIAL_ADMIN_PASSWORD the first visitor of the admin page sets one up.
# With them the admin is made before the API starts. The admin page stays on
# 127.0.0.1 until GET /api/ answers "setup": true (a user exists).

install_nginx_proxy_manager() {
  ensure_docker
  local admin email pass out login _
  need_port 80 tcp "$PROJECT" fixed
  need_port 443 tcp "$PROJECT" fixed
  choose_port 81
  admin="$APP_PORT"
  need_port "$admin" tcp "$PROJECT"
  step 40 "Preparing Nginx Proxy Manager"
  pass="$(secret admin 24)"
  email="${APP_EMAIL:-admin@example.com}"
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  npm:
    image: jc21/nginx-proxy-manager:latest
    container_name: velo-nginx-proxy-manager
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "127.0.0.1:$admin:81"
    environment:
      INITIAL_ADMIN_EMAIL: "$email"
      INITIAL_ADMIN_PASSWORD: "$pass"
    volumes:
      - data:/data
      - letsencrypt:/etc/letsencrypt
volumes:
  data: {}
  letsencrypt: {}
EOF
  compose_up "$APP_DIR" 60 "Starting Nginx Proxy Manager"
  open_port 80 tcp
  open_port 443 tcp
  step 75 "Waiting for the admin page to answer"
  wait_http "http://127.0.0.1:$admin/" 240 || fail "Nginx Proxy Manager did not start in time. See: docker logs velo-nginx-proxy-manager"
  step 80 "Checking the admin account"
  out=""
  for _ in $(seq 1 60); do
    out="$(curl -s --max-time 5 "http://127.0.0.1:$admin/api/" || true)"
    case "$out" in *'"setup"'*) break ;; esac
    sleep 3
  done
  if ! grep -Eq '"setup": *true' <<<"$out"; then
    echo "Nginx Proxy Manager API: $(head -c 300 <<<"$out")" >&2
    fail "Nginx Proxy Manager is installed, but its admin account was not created, so its admin page stays private for now (not reachable from the internet). Run the same command again."
  fi
  if printf '{"identity":"%s","secret":"%s"}' "$email" "$pass" | curl -sf -o /dev/null --max-time 15 -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$admin/api/tokens"; then
    login="E-mail:    $email
Password:  $pass"
  else
    login="Login:     the admin account was set up on an earlier install: sign in with the e-mail and password chosen then."
  fi
  go_public "$admin" http
  write_info <<EOF
Admin:     $(url_for http "$admin")/
$login

Your sites: ports 80 and 443. Point a domain at this server, then add it under Hosts, Proxy Hosts.
Files:     $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
