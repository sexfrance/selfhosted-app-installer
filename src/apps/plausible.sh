# shellcheck shell=bash
# Plausible Analytics Community Edition (v3.0.1), with PostgreSQL and
# ClickHouse, from its official community-edition repository.
#
# Plausible CE lets the first visitor register as the owner (after that, only
# invited people can: DISABLE_REGISTRATION defaults to invite_only). It has no
# setting for the first user, so plausible_owner makes it the way its sign-up
# page does (Plausible.Auth.User.new, then Repo.insert; v3.0.1,
# lib/plausible_web/live/register_form.ex) through the release's own "rpc"
# command, while Plausible is on 127.0.0.1 only.

PLAUSIBLE_REF="v3.0.1"

# $1: the compose directory, $2: the e-mail, $3: the password. The e-mail and
# password go through a file in the container's /tmp that only the app can
# read, removed as soon as it is read. Prints "created", "exists" (an account
# is already there) or what went wrong.
plausible_owner() {
  printf '%s\n%s' "$2" "$3" | (cd "$1" && docker compose -p "$PROJECT" exec -T plausible sh -c 'umask 077; cat > /tmp/velo-apps-owner')
  (cd "$1" && docker compose -p "$PROJECT" exec -T plausible /app/bin/plausible rpc '
f = "/tmp/velo-apps-owner"
[e, p] = String.split(File.read!(f), "\n", parts: 2)
File.rm(f)
if Plausible.Repo.exists?(Plausible.Auth.User) do
  IO.puts("exists")
else
  attrs = %{"name" => "Admin", "email" => e, "password" => p, "password_confirmation" => p}
  case Plausible.Repo.insert(Plausible.Auth.User.new(attrs)) do
    {:ok, _} -> IO.puts("created")
    {:error, c} -> IO.puts("refused: " <> inspect(c.errors))
  end
end
')
}

install_plausible() {
  ensure_docker
  need_cmd git git
  local port base key totp dir email pass out login _
  dir="$APP_DIR/ce"
  if [ -n "$APP_DOMAIN" ]; then
    choose_port 8086
    port="$APP_PORT"
    base="https://$APP_DOMAIN"
  else
    choose_port 8000
    port="$APP_PORT"
    base="$(url_for http "$port")"
  fi
  need_port "$port" tcp "$PROJECT"
  step 20 "Downloading Plausible Community Edition"
  if [ ! -d "$dir/.git" ]; then
    git clone -q -b "$PLAUSIBLE_REF" --single-branch https://github.com/plausible/community-edition "$dir"
  fi
  key="$(secret key-base 64)"
  if [ ! -s "$APP_DIR/.secrets/totp" ]; then
    head -c 32 /dev/urandom | base64 | tr -d '\n' > "$APP_DIR/.secrets/totp"
    chmod 600 "$APP_DIR/.secrets/totp"
  fi
  totp="$(cat "$APP_DIR/.secrets/totp")"
  umask 077
  cat > "$dir/.env" <<EOF
BASE_URL=$base
SECRET_KEY_BASE=$key
TOTP_VAULT_KEY=$totp
EOF
  umask 022
  cat > "$dir/compose.override.yml" <<EOF
services:
  plausible:
    ports:
      - "127.0.0.1:$port:8000"
EOF
  pass="$(strong_secret owner 24)"
  email="${APP_EMAIL:-admin@example.com}"
  compose_up "$dir" 50 "Starting Plausible and its databases"
  step 75 "Waiting for Plausible to answer (the first start takes a few minutes)"
  wait_http "http://127.0.0.1:$port/" 600 || fail "Plausible did not start in time. See: cd $dir && docker compose -p $PROJECT logs plausible"
  step 80 "Creating your owner account"
  out=""
  for _ in $(seq 1 12); do
    out="$(plausible_owner "$dir" "$email" "$pass" 2>&1 || true)"
    if grep -qxE 'created|exists' <<<"$out"; then break; fi
    sleep 5
  done
  if grep -qx created <<<"$out"; then
    touch "$APP_DIR/.secrets/owner-created"
  elif ! grep -qx exists <<<"$out"; then
    (cd "$dir" && docker compose -p "$PROJECT" exec -T plausible rm -f /tmp/velo-apps-owner) >/dev/null 2>&1 || true
    echo "Plausible owner setup: $(tail -n 5 <<<"$out")" >&2
    fail "Plausible is installed, but its owner account could not be created, so it stays private for now (not reachable from the internet). Run the same command again."
  fi
  if [ -n "$APP_DOMAIN" ]; then use_domain "$port"; else go_public "$port" http "$dir/compose.override.yml"; fi
  if [ -f "$APP_DIR/.secrets/owner-created" ]; then
    login="E-mail:    $email
Password:  $pass

You can change both in your Plausible account settings."
  else
    login="Login:     your owner account was made on an earlier install: sign in with the e-mail and password chosen then."
  fi
  write_info <<EOF
Open:      $base/
$login

Files:     $dir (docker compose -p $PROJECT ps)
EOF
}

uninstall_plausible() {
  compose_remove "$APP_DIR/ce" "$1"
}
