# shellcheck shell=bash
# Vaultwarden.
#
# Vaultwarden runs with sign-ups closed, so a stranger cannot make an
# account. The script invites your e-mail (--email) through the admin page:
# it signs in with the admin token and calls POST /admin/invite. With no mail
# server set up, an invited address may then create its account on the
# sign-up page (Vaultwarden wiki, "Disable registration of new users"). The
# admin page itself needs the 48-character admin token.

# $1: the address on 127.0.0.1, $2: the admin token, $3: the e-mail. Prints
# the HTTP status of the invite (200 invited, 409 already there), or "login"
# when the admin page did not sign in.
vw_invite() {
  local jwt
  jwt="$(printf 'token=%s' "$2" | curl -ks -D - -o /dev/null --max-time 20 -H 'Content-Type: application/x-www-form-urlencoded' --data-binary @- "$1/admin" 2>/dev/null | tr -d '\r' | sed -n 's/^[Ss][Ee][Tt]-[Cc][Oo][Oo][Kk][Ii][Ee]: *VW_ADMIN=\([^;]*\).*/\1/p' || true)"
  if [ -z "$jwt" ]; then
    echo login
    return 0
  fi
  printf 'header = "Cookie: VW_ADMIN=%s"\n' "$jwt" |
    curl -ks -o /dev/null -w '%{http_code}' --max-time 20 -K - -H 'Content-Type: application/json' --data-binary "{\"email\":\"$3\"}" "$1/admin/invite"
}

install_vaultwarden() {
  ensure_docker
  local port url local_url token tls host san code invited account _
  token="$(secret admin-token 48)"
  if [ -n "$APP_DOMAIN" ]; then
    choose_port 8085
    port="$APP_PORT"
    url="https://$APP_DOMAIN"
    local_url="http://127.0.0.1:$port"
    tls=""
  else
    choose_port 8443
    port="$APP_PORT"
    url="$(url_for https "$port")"
    local_url="https://127.0.0.1:$port"
    tls="      ROCKET_TLS: '{certs=\"/ssl/cert.pem\",key=\"/ssl/key.pem\"}'"
    if [ ! -s "$APP_DIR/ssl/key.pem" ]; then
      step 25 "Making a certificate for HTTPS"
      need_cmd openssl openssl
      mkdir -p "$APP_DIR/ssl"
      host="$(server_host)"
      case "$host" in
        *[!0-9.]*) case "$host" in *:*) san="IP:$host" ;; *) san="DNS:$host" ;; esac ;;
        *) san="IP:$host" ;;
      esac
      if openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$host" -addext "subjectAltName=$san" -keyout "$APP_DIR/ssl/key.pem" -out "$APP_DIR/ssl/cert.pem" >/dev/null 2>&1; then :; else
        openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=vaultwarden" -keyout "$APP_DIR/ssl/key.pem" -out "$APP_DIR/ssl/cert.pem" >/dev/null 2>&1
      fi
      chmod 600 "$APP_DIR/ssl/key.pem"
    fi
  fi
  need_port "$port" tcp "$PROJECT"
  step 40 "Preparing Vaultwarden"
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: velo-vaultwarden
    restart: unless-stopped
    ports:
      - "127.0.0.1:$port:80"
    environment:
      DOMAIN: "$url"
      SIGNUPS_ALLOWED: "false"
      ADMIN_TOKEN: "$token"
$tls
    volumes:
      - data:/data
      - ./ssl:/ssl:ro
volumes:
  data: {}
EOF
  mkdir -p "$APP_DIR/ssl"
  compose_up "$APP_DIR" 60 "Starting Vaultwarden"
  step 75 "Waiting for Vaultwarden to answer"
  wait_http "$local_url/" 180 || fail "Vaultwarden did not start in time. See: docker logs velo-vaultwarden"
  step 80 "Inviting your e-mail address"
  invited=""
  if [ -s "$APP_DIR/.secrets/invited" ]; then
    invited="$(cat "$APP_DIR/.secrets/invited")"
  elif [ -n "$APP_EMAIL" ]; then
    code=""
    for _ in $(seq 1 10); do
      code="$(vw_invite "$local_url" "$token" "$APP_EMAIL" || true)"
      case "$code" in 200|409|login) break ;; esac
      sleep 3
    done
    case "$code" in
      200|409)
        invited="$APP_EMAIL"
        printf '%s\n' "$invited" > "$APP_DIR/.secrets/invited"
        chmod 600 "$APP_DIR/.secrets/invited"
        ;;
      *) echo "Vaultwarden invite: $code (the account can still be made through the admin page)" >&2 ;;
    esac
  fi
  if [ -n "$APP_DOMAIN" ]; then use_domain "$port"; else go_public "$port" https; fi
  if [ -n "$invited" ]; then
    account="create it at $url/#/signup with the e-mail $invited,
              then sign in at $url/
              Sign-ups are closed: only this address is invited, so nobody else can make an account."
  else
    account="sign-ups are closed, so nobody else can make an account. To make yours, open the
              admin page with the token below, invite your e-mail address under Users, then
              create your account at $url/#/signup with that address."
  fi
  write_info <<EOF
Open:         $url/
Your account: $account
              Choose a strong master password and keep it safe: nobody can recover it for you.

Admin page:   $url/admin
Admin token:  $token

Without a domain the page uses a self-signed certificate: accept it once in the browser.
Files:        $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
