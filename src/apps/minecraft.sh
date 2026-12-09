# shellcheck shell=bash
# Minecraft Java Edition server (itzg/minecraft-server).
#
# Installing it means accepting the Minecraft EULA: run_install asks first
# (or takes --accept-eula). Only the game port is published; RCON (25575)
# stays inside Docker.

install_minecraft() {
  ensure_docker
  local port mem_mb heap out _
  choose_port 25565 tcp 25566 25567 25568 25569
  port="$APP_PORT"
  need_port "$port" tcp "$PROJECT"
  step 30 "Preparing the Minecraft server"
  mem_mb="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
  # 60% of the memory for the game heap. Java needs about a quarter more
  # than the heap on top (the image's docs), so the game takes about three
  # quarters in all and leaves the rest for the system and other apps.
  heap=$((mem_mb * 3 / 5))
  if [ "$heap" -lt 1024 ]; then heap=1024; fi
  if [ "$heap" -gt 16384 ]; then heap=16384; fi
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  minecraft:
    image: itzg/minecraft-server:latest
    container_name: velo-minecraft
    restart: unless-stopped
    tty: true
    stdin_open: true
    environment:
      EULA: "TRUE"
      MEMORY: "${heap}M"
      MOTD: "A Minecraft server"
    ports:
      - "$port:25565"
    volumes:
      - data:/data
volumes:
  data: {}
EOF
  compose_up "$APP_DIR" 50 "Starting the Minecraft server"
  open_port "$port" tcp
  step 70 "Generating the world (the first start takes a few minutes)"
  for _ in $(seq 1 120); do
    out="$(docker logs --tail 200 velo-minecraft 2>&1 || true)"
    case "$out" in *"Done ("*) break ;; esac
    sleep 5
  done
  write_info <<EOF
Address:   $(url_host)$([ "$port" = 25565 ] || printf ':%s' "$port")
Memory:    ${heap} MB for the game
Console:   docker exec -i velo-minecraft rcon-cli
Settings:  docker compose -p $PROJECT exec minecraft cat /data/server.properties
Files:     $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
