# shellcheck shell=bash
# Nextcloud, with MariaDB, Redis and its background jobs.
#
# The image installs Nextcloud with NEXTCLOUD_ADMIN_USER/PASSWORD before it
# starts Apache. If that install fails, a restarted container serves the
# browser installer instead, so Nextcloud stays on 127.0.0.1 until
# "occ status" says it is installed.

install_nextcloud() {
  ensure_docker
  local port url dbpass rootpass adminpass trusted extra out _
  if [ -n "$APP_DOMAIN" ]; then
    choose_port 8082
    url="https://$APP_DOMAIN"
  else
    choose_port 80
    url="$(url_for http "$APP_PORT")"
  fi
  port="$APP_PORT"
  need_port "$port" tcp "$PROJECT"
  step 30 "Preparing Nextcloud and its database"
  dbpass="$(secret db 32)"
  rootpass="$(secret dbroot 32)"
  adminpass="$(secret admin 20)"
  trusted="$(server_host) localhost"
  extra=""
  if [ -n "$APP_DOMAIN" ]; then
    trusted="$APP_DOMAIN $trusted"
    extra="      OVERWRITEPROTOCOL: https
      OVERWRITEHOST: \"$APP_DOMAIN\"
      OVERWRITECLIURL: \"https://$APP_DOMAIN\"
      TRUSTED_PROXIES: \"127.0.0.1 172.16.0.0/12 192.168.0.0/16 10.0.0.0/8\""
  fi
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  db:
    image: mariadb:11
    restart: unless-stopped
    command: --transaction-isolation=READ-COMMITTED --log-bin=binlog --binlog-format=ROW
    environment:
      MARIADB_DATABASE: nextcloud
      MARIADB_USER: nextcloud
      MARIADB_PASSWORD: "$dbpass"
      MARIADB_ROOT_PASSWORD: "$rootpass"
    volumes:
      - db:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 30
  redis:
    image: redis:7-alpine
    restart: unless-stopped
  app:
    image: nextcloud:stable-apache
    container_name: velo-nextcloud
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
      redis:
        condition: service_started
    ports:
      - "127.0.0.1:$port:80"
    environment:
      MYSQL_HOST: db
      MYSQL_DATABASE: nextcloud
      MYSQL_USER: nextcloud
      MYSQL_PASSWORD: "$dbpass"
      NEXTCLOUD_ADMIN_USER: admin
      NEXTCLOUD_ADMIN_PASSWORD: "$adminpass"
      NEXTCLOUD_TRUSTED_DOMAINS: "$trusted"
      REDIS_HOST: redis
$extra
    volumes:
      - html:/var/www/html
  cron:
    image: nextcloud:stable-apache
    restart: unless-stopped
    entrypoint: /cron.sh
    depends_on:
      - app
    volumes:
      - html:/var/www/html
volumes:
  db: {}
  html: {}
EOF
  compose_up "$APP_DIR" 45 "Starting Nextcloud"
  step 65 "Setting up Nextcloud (the first start takes a few minutes)"
  out=""
  for _ in $(seq 1 150); do
    out="$(cd "$APP_DIR" && docker compose -p "$PROJECT" exec -T -u www-data app php occ status 2>/dev/null || true)"
    case "$out" in *"installed: true"*) break ;; esac
    sleep 5
  done
  case "$out" in
    *"installed: true"*) ;;
    *) fail "Nextcloud is installed, but its first setup did not finish in time, so it stays private for now (not reachable from the internet). Run the same command again. Details: docker logs velo-nextcloud" ;;
  esac
  if [ -n "$APP_DOMAIN" ]; then use_domain "$port"; else go_public "$port" http; fi
  write_info <<EOF
Open:      $url/
User:      admin
Password:  $adminpass

Database:  MariaDB in Docker, database and user "nextcloud", password $dbpass
Files:     $APP_DIR (docker compose -p $PROJECT ps)
Commands:  docker compose -p $PROJECT exec -u www-data app php occ <command>
EOF
}
