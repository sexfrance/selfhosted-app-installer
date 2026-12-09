# shellcheck shell=bash
# Coolify, through its own installer (it publishes ports 8000, 80, 443, 6001
# and 6002 itself).
#
# Coolify's documented automated install: with ROOT_USER_EMAIL and
# ROOT_USER_PASSWORD (8+ characters with capital and small letters, a digit
# and a symbol) its installer makes the root account and switches browser
# registration off, "so the registration page is never exposed"
# (coolify.io/docs, Installation). Docker is installed first, from Docker's
# own repository, so Coolify's installer finds it and keeps it.

COOLIFY_CONTAINERS="coolify coolify-realtime coolify-db coolify-redis coolify-proxy coolify-sentinel"

install_coolify() {
  local email pass p
  if in_container; then
    fail "Coolify needs a virtual machine or a dedicated server: it does not run inside a container."
  fi
  ensure_docker
  pass="$(secret root 20)-Vr9"
  email="${APP_EMAIL:-admin@example.com}"
  if [ -s /data/coolify/source/.env ] && docker inspect coolify >/dev/null 2>&1; then
    step 60 "Coolify is already installed: checking that it runs"
    docker start coolify-db coolify-redis coolify-realtime coolify coolify-proxy >/dev/null 2>&1 || true
  else
    if [ ! -s /data/coolify/source/.env ]; then
      for p in 8000 6001 6002 80 443; do need_port "$p" tcp "" fixed; done
    fi
    step 15 "Running Coolify's own installer (this takes several minutes)"
    curl -fsSL https://cdn.coollabs.io/coolify/install.sh -o "$STATE_DIR/coolify-install.sh"
    env ROOT_USERNAME=admin ROOT_USER_EMAIL="$email" ROOT_USER_PASSWORD="$pass" bash "$STATE_DIR/coolify-install.sh"
  fi
  for p in 8000 80 443 6001 6002; do open_port "$p" tcp; done
  step 90 "Waiting for Coolify to answer"
  wait_http "http://127.0.0.1:8000/" 300 || fail "Coolify did not start in time. See: docker ps, and docker logs coolify"
  write_info <<EOF
Open:      $(url_for http 8000)/
E-mail:    $email
Password:  $pass

If Coolify was already set up before, use the account you created then.
Files:     /data/coolify
EOF
}

# Coolify's own containers go; the apps you deployed with it are separate
# containers and keep running. $1 = 1: also its database, Redis, network and
# /data/coolify, as in Coolify's uninstall guide.
uninstall_coolify() {
  local c
  command -v docker >/dev/null 2>&1 || return 0
  for c in $COOLIFY_CONTAINERS; do
    docker rm -f "$c" >/dev/null 2>&1 || true
  done
  if [ "$1" = 1 ]; then
    docker volume rm coolify-db coolify-redis >/dev/null 2>&1 || true
    docker network rm coolify >/dev/null 2>&1 || true
    rm -rf /data/coolify
  fi
}
