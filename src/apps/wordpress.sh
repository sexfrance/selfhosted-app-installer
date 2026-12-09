# shellcheck shell=bash
# WordPress, with MariaDB.
#
# A WordPress with no site yet shows its install page to the first visitor
# (who would choose the admin). WP-CLI installs the site while WordPress is
# on 127.0.0.1 only; it goes public once "wp core is-installed" says so.

install_wordpress() {
  ensure_docker
  local port url dbpass rootpass adminpass email _
  if [ -n "$APP_DOMAIN" ]; then
    choose_port 8081
    url="https://$APP_DOMAIN"
  else
    choose_port 80
    url="$(url_for http "$APP_PORT")"
  fi
  port="$APP_PORT"
  need_port "$port" tcp "$PROJECT"
  step 30 "Preparing WordPress and its database"
  dbpass="$(secret db 32)"
  rootpass="$(secret dbroot 32)"
  adminpass="$(secret admin 20)"
  email="${APP_EMAIL:-admin@example.com}"
  cat > "$APP_DIR/compose.yaml" <<EOF
services:
  db:
    image: mariadb:11
    restart: unless-stopped
    environment:
      MARIADB_DATABASE: wordpress
      MARIADB_USER: wordpress
      MARIADB_PASSWORD: "$dbpass"
      MARIADB_ROOT_PASSWORD: "$rootpass"
    volumes:
      - db:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 30
  wordpress:
    image: wordpress:6-apache
    container_name: velo-wordpress
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
    ports:
      - "127.0.0.1:$port:80"
    environment:
      WORDPRESS_DB_HOST: db
      WORDPRESS_DB_NAME: wordpress
      WORDPRESS_DB_USER: wordpress
      WORDPRESS_DB_PASSWORD: "$dbpass"
    volumes:
      - html:/var/www/html
  cli:
    image: wordpress:cli
    profiles: ["cli"]
    user: "33:33"
    depends_on:
      - wordpress
    environment:
      WORDPRESS_DB_HOST: db
      WORDPRESS_DB_NAME: wordpress
      WORDPRESS_DB_USER: wordpress
      WORDPRESS_DB_PASSWORD: "$dbpass"
    volumes:
      - html:/var/www/html
volumes:
  db: {}
  html: {}
EOF
  compose_up "$APP_DIR" 50 "Starting WordPress"
  (cd "$APP_DIR" && docker compose -p "$PROJECT" --profile cli pull -q cli)
  step 70 "Setting up your site"
  for _ in $(seq 1 60); do
    if (cd "$APP_DIR" && docker compose -p "$PROJECT" run --rm -T cli wp core is-installed) >/dev/null 2>&1; then break; fi
    if (cd "$APP_DIR" && docker compose -p "$PROJECT" run --rm -T cli wp core install --url="$url" --title="My WordPress site" --admin_user=admin --admin_password="$adminpass" --admin_email="$email" --skip-email) >/dev/null 2>&1; then break; fi
    sleep 5
  done
  (cd "$APP_DIR" && docker compose -p "$PROJECT" run --rm -T cli wp core is-installed) >/dev/null 2>&1 || fail "WordPress is installed, but its site could not be set up yet, so it stays private for now (not reachable from the internet). Run the same command again."
  if [ -n "$APP_DOMAIN" ]; then use_domain "$port"; else go_public "$port" http; fi
  write_info <<EOF
Site:      $url/
Admin:     $url/wp-admin/
User:      admin
Password:  $adminpass

Database:  MariaDB in Docker, database and user "wordpress", password $dbpass
Files:     $APP_DIR (docker compose -p $PROJECT ps)
EOF
}
