# shellcheck shell=bash
# Uptime Kuma 1.x.
#
# Uptime Kuma 1.x (Node 18, socket.io-client in /app/node_modules) has no
# setting or command that makes the first user: its setup page sends a
# "setup" message over socket.io, accepted only while there is no user.
# kuma_setup sends that same message from inside the container while the app
# is on 127.0.0.1 only.

# Creates the user "admin" with the password given on stdin. Prints
# "created", "exists" (a user is already there) or what went wrong.
kuma_setup() {
  docker exec -i velo-uptime-kuma node -e '
const pass = require("fs").readFileSync(0, "utf8");
const { io } = require("/app/node_modules/socket.io-client");
const s = io("http://127.0.0.1:3001", { transports: ["websocket"], reconnection: false, timeout: 20000 });
const end = (text, code) => { console.log(text); s.close(); process.exit(code); };
setTimeout(() => end("no answer", 1), 30000);
s.on("connect_error", (e) => end("could not connect: " + e.message, 1));
s.on("connect", () => {
  s.emit("needSetup", (need) => {
    if (!need) return end("exists", 0);
    s.emit("setup", "admin", pass, (r) => end(r && r.ok ? "created" : "refused: " + (r && r.msg), r && r.ok ? 0 : 1));
  });
});
'
}

install_uptime_kuma() {
  ensure_docker
  local port url pass out login _
  if [ -n "$APP_DOMAIN" ]; then
    choose_port 8083
    url="https://$APP_DOMAIN"
  else
    choose_port 3001
    url="$(url_for http "$APP_PORT")"
  fi
  port="$APP_PORT"
  need_port "$port" tcp "$PROJECT"
  step 40 "Preparing Uptime Kuma"
  pass="$(strong_secret admin 24)"
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  uptime-kuma:
    image: louislam/uptime-kuma:1
    container_name: velo-uptime-kuma
    restart: unless-stopped
    ports:
      - "127.0.0.1:$port:3001"
    volumes:
      - data:/app/data
volumes:
  data: {}
EOF
  compose_up "$APP_DIR" 60 "Starting Uptime Kuma"
  step 75 "Waiting for Uptime Kuma to answer"
  wait_http "http://127.0.0.1:$port/" 240 || fail "Uptime Kuma did not start in time. See: docker logs velo-uptime-kuma"
  step 80 "Creating your admin account"
  out=""
  for _ in $(seq 1 12); do
    out="$(printf '%s' "$pass" | kuma_setup 2>&1 || true)"
    if grep -qxE 'created|exists' <<<"$out"; then break; fi
    sleep 5
  done
  if grep -qx created <<<"$out"; then
    touch "$APP_DIR/.secrets/admin-created"
  elif ! grep -qx exists <<<"$out"; then
    echo "Uptime Kuma setup: $(tail -n 5 <<<"$out")" >&2
    fail "Uptime Kuma is installed, but its admin account could not be created, so it stays private for now (not reachable from the internet). Run the same command again."
  fi
  if [ -n "$APP_DOMAIN" ]; then use_domain "$port"; else go_public "$port" http; fi
  if [ -f "$APP_DIR/.secrets/admin-created" ]; then
    login="User:      admin
Password:  $pass

You can change the password in Uptime Kuma under Settings, Security."
  else
    login="Login:     your admin account was made on an earlier install: sign in with the user and password chosen then.
           Forgot the password? Run: docker exec -it velo-uptime-kuma npm run reset-password"
  fi
  write_info <<EOF
Open:      $url/
$login

Files:     $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
