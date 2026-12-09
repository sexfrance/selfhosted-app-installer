# shellcheck shell=bash
# Docker + Portainer.
#
# Portainer makes the admin from --admin-password-file as it starts (when it
# has none yet). It stays on 127.0.0.1 until its API confirms an admin
# exists: GET /api/users/admin/check answers 204, or 404 when there is none.

install_docker_portainer() {
  ensure_docker
  local port pass code _
  choose_port 9443
  port="$APP_PORT"
  need_port "$port" tcp "$PROJECT"
  step 40 "Preparing Portainer"
  pass="$(secret admin 24)"
  printf '%s' "$pass" > "$APP_DIR/admin-password"
  chmod 600 "$APP_DIR/admin-password"
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  portainer:
    image: portainer/portainer-ce:lts
    container_name: velo-portainer
    restart: unless-stopped
    command: --admin-password-file /run/velo-apps/admin-password
    ports:
      - "127.0.0.1:$port:9443"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - portainer_data:/data
      - ./admin-password:/run/velo-apps/admin-password:ro
volumes:
  portainer_data: {}
EOF
  compose_up "$APP_DIR" 60 "Starting Portainer"
  step 75 "Checking Portainer's admin account"
  wait_http "https://127.0.0.1:$port/" 180 || fail "Portainer did not start in time. See: docker logs velo-portainer"
  code=""
  for _ in $(seq 1 20); do
    code="$(curl -ks -o /dev/null -w '%{http_code}' --max-time 10 "https://127.0.0.1:$port/api/users/admin/check" || true)"
    case "$code" in 204|404) break ;; esac
    sleep 3
  done
  [ "$code" = 204 ] || fail "Portainer started without its admin account, so it stays private for now (not reachable from the internet). Run the same command again."
  go_public "$port" https
  write_info <<EOF
Open:      $(url_for https "$port")/
User:      admin
Password:  $pass

The page uses a self-signed certificate: your browser asks you to accept it once.
Files:     $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
