#!/usr/bin/env bash
# velo-apps: install popular self-hosted apps with one command. Every app in one file.
# Usage: sudo bash velo-apps.sh (menu), or: sudo bash velo-apps.sh help
#
# velo-apps 1.0.0 by VeloRDP, MIT licence.
# Source and help: https://github.com/sexfrance/selfhosted-app-installer
# Built by tools/build.sh from src/: change the files in src/, not this one.
#
# Everything is a function until the last line, so `curl ... | bash` reads
# the whole script before anything runs.
set -Eeuo pipefail
umask 022
export DEBIAN_FRONTEND=noninteractive LC_ALL=C

# velo-apps: the part every installer shares.
#
# tools/build.sh puts this file at the top of velo-apps.sh and of every script
# in apps/, followed by the apps' own install_<app> functions. Rules every app
# keeps:
#  - safe to run again: every step checks what is already there and keeps the
#    data, Docker volumes and passwords of an earlier run (the passwords live
#    in /opt/velo-apps/<app>/.secrets);
#  - Debian, Ubuntu and the Red Hat family (RHEL, AlmaLinux, Rocky Linux,
#    CentOS Stream, Fedora). Docker comes from Docker's own repository when
#    it is missing;
#  - never leaves a first-visit setup page open: a web app listens on
#    127.0.0.1 only until the script has created its admin account, and only
#    then is it opened to the internet (go_public) or served on its domain.
#    Scanners find a new server within minutes, and whoever opens such a page
#    first would own the app;
#  - passwords are generated on this server and written only to
#    /root/velo-apps/<app>.txt (root only). Nothing is sent anywhere;
#  - never removes anything that was already on the server.

VELO_VERSION="1.0.0"
# shellcheck disable=SC2034 # used by src/cli.sh and src/standalone.sh
VELO_REPO="https://github.com/sexfrance/selfhosted-app-installer"
VELO_HOME="/opt/velo-apps"
VELO_STATE="/var/lib/velo-apps"
VELO_INFO="/root/velo-apps"
CADDY_DIR="$VELO_HOME/caddy"

# Every app, in menu order.
VELO_APP_IDS="docker-portainer wordpress nextcloud uptime-kuma n8n vaultwarden minecraft wireguard nginx-proxy-manager coolify plausible"

# name|summary|recommended vCPU|recommended RAM (GB)|recommended disk (GB)|
# typical minutes|ports|traits
# Traits: docker (runs in Docker), domain (accepts --domain), email (the
# e-mail is the login), eula (a licence to accept first), vm (not inside a
# container), fixedport (--port does not apply).
app_meta() {
  case "$1" in
    docker-portainer) echo "Docker + Portainer|Docker with Portainer, a web page to run and watch your containers.|1|1|10|3|9443 (HTTPS)|docker" ;;
    wordpress) echo "WordPress|The website and blog builder, ready to log in, with its own database.|1|2|10|4|80|docker domain" ;;
    nextcloud) echo "Nextcloud|Your own cloud for files, calendars and contacts.|2|4|30|6|80|docker domain" ;;
    uptime-kuma) echo "Uptime Kuma|Watches your sites and services and tells you when one goes down.|1|1|5|2|3001|docker domain" ;;
    n8n) echo "n8n|Workflow automation: connect apps and APIs without writing a server.|1|2|10|3|5678|docker domain email" ;;
    vaultwarden) echo "Vaultwarden|A password manager server that works with the Bitwarden apps.|1|1|5|2|8443 (HTTPS)|docker domain email" ;;
    minecraft) echo "Minecraft server|A Minecraft Java Edition server. The game takes about three quarters of the server's memory.|2|4|10|5|25565|docker eula" ;;
    wireguard) echo "WireGuard VPN|Your own VPN, with a first device ready to import.|1|1|1|2|51820/udp|vm" ;;
    nginx-proxy-manager) echo "Nginx Proxy Manager|Point your domains at apps on this server, with free HTTPS certificates.|1|1|5|3|80, 443, 81 (admin)|docker email" ;;
    coolify) echo "Coolify|A self-hosted platform to deploy apps, databases and sites from Git.|2|4|40|8|8000, 80, 443, 6001, 6002|docker email vm fixedport" ;;
    plausible) echo "Plausible Analytics|Simple, privacy-friendly website analytics (Community Edition).|1|2|20|8|8000|docker domain email" ;;
    *) return 1 ;;
  esac
}

is_app() {
  [ -n "${1:-}" ] || return 1
  case " $VELO_APP_IDS " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Field $2 of the app's line in app_meta (1 = name, 8 = traits).
app_field() {
  app_meta "$1" | cut -d'|' -f"$2"
}

app_has() {
  case " $(app_field "$1" 8) " in
    *" $2 "*) return 0 ;;
    *) return 1 ;;
  esac
}

APP_ID=""
APP_NAME=""
PROJECT=""
APP_DIR=""
STATE_DIR=""
INFO_FILE=""
LOG_FILE=""
APP_PORT=""
APP_DOMAIN=""
APP_EMAIL=""
APP_HOST=""
APP_EULA=""
OPT_DOMAIN_GIVEN=0
CURRENT_STEP="Starting"
PROGRESS=0
OS_FAMILY=""
OS_ID=""
OS_LIKE=""
OS_CODENAME=""
OS_UBUNTU_CODENAME=""
OS_PRETTY=""
APT_UPDATED=0
# 1 while an install runs: its output goes to the log, and fd 3 / fd 4 are
# the terminal.
VELO_LOGGING=0

app_context() {
  is_app "${1:-}" || die "There is no app called \"${1:-}\". See them all with: velo-apps.sh list"
  APP_ID="$1"
  APP_NAME="$(app_field "$1" 1)"
  PROJECT="velo-$1"
  APP_DIR="$VELO_HOME/$1"
  STATE_DIR="$VELO_STATE/$1"
  INFO_FILE="$VELO_INFO/$1.txt"
  LOG_FILE="$STATE_DIR/install.log"
}

# ---------------------------------------------------------------------------
# Talking to the person at the terminal
# ---------------------------------------------------------------------------

die() {
  printf 'velo-apps: %s\n' "$*" >&2
  exit 2
}

# To the terminal, and into the install log while one is open.
say() {
  printf '%s\n' "$*"
  if [ "$VELO_LOGGING" = 1 ]; then printf '%s\n' "$*" >&3; fi
}

shout() {
  printf '%s\n' "$*" >&2
  if [ "$VELO_LOGGING" = 1 ]; then printf '%s\n' "$*" >&4; fi
}

have_tty() {
  [ -e /dev/tty ] && (exec </dev/tty) 2>/dev/null
}

# Asks on the terminal (also under `curl | bash`, where stdin is the script).
ask() {
  local answer=""
  printf '%s' "$1" >/dev/tty
  IFS= read -r answer </dev/tty || true
  printf '%s' "$answer"
}

need_root() {
  [ "$(id -u)" = 0 ] && return 0
  die "This needs root. Run it with sudo, for example: curl -sL https://velordp.cloud/apps.sh | sudo bash"
}

set_status() {
  mkdir -p "$STATE_DIR"
  printf '%s %s %s\n' "$1" "$2" "$3" > "$STATE_DIR/status.tmp"
  mv -f "$STATE_DIR/status.tmp" "$STATE_DIR/status"
}

step() {
  PROGRESS="$1"
  CURRENT_STEP="$2"
  set_status running "$1" "$2"
  say "==> [$1%] $2"
}

fail() {
  trap - ERR
  set_status failed "$PROGRESS" "$1"
  shout ""
  shout "!! $1"
  after_failure 0
  exit 1
}

on_error() {
  local code=$?
  trap - ERR
  set_status failed "$PROGRESS" "Stopped while: $CURRENT_STEP (line $1, exit $code)"
  shout ""
  shout "!! $APP_NAME stopped while: $CURRENT_STEP (line $1, exit $code)"
  after_failure 1
  exit "$code"
}

# After a failure: the end of the log ($1 = 1), that nothing was lost, and
# what to do next.
after_failure() {
  [ "$VELO_LOGGING" = 1 ] || return 0
  {
    if [ "$1" = 1 ]; then
      printf '\nThe last lines of the log:\n'
      tail -n 15 "$LOG_FILE" | sed 's/^/  | /'
    fi
    printf '\nNothing on this server was removed, and what was done so far is kept.\n'
    printf 'Once the cause is fixed, run the same command again: it carries on from there.\n'
    printf 'Full log: %s\n' "$LOG_FILE"
  } >&4
}

# ---------------------------------------------------------------------------
# Options: --port, --domain, --email, --host, --accept-eula
# ---------------------------------------------------------------------------

install_options_help() {
  cat <<'EOF'
  --port N          The port the app is reached on. Default: the app's own port,
                    or a free one nearby when another program already uses it.
  --domain NAME     Serve the app on this domain over HTTPS, with a free
                    certificate. Point the domain at this server first.
  --email ADDRESS   Your e-mail: the app's login where it uses one, and the
                    contact for the HTTPS certificate.
  --host ADDRESS    The address written in your login file (default: this
                    server's address). Useful behind NAT.
  --accept-eula     Minecraft only: you accept the Minecraft EULA
                    (https://aka.ms/MinecraftEULA).
EOF
}

parse_install_flags() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --port|--domain|--email|--host)
        if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value, for example: $1 $(flag_example "$1")"; fi
        set_flag "$1" "$2"
        shift 2
        ;;
      --port=*|--domain=*|--email=*|--host=*)
        set_flag "${1%%=*}" "${1#*=}"
        shift
        ;;
      --accept-eula)
        APP_EULA=yes
        shift
        ;;
      *) die "Unknown option: $1 (see: velo-apps.sh help)" ;;
    esac
  done
}

flag_example() {
  case "$1" in
    --port) echo 8080 ;;
    --domain) echo cloud.example.com ;;
    --email) echo you@example.com ;;
    *) echo 203.0.113.10 ;;
  esac
}

set_flag() {
  case "$1" in
    --port) APP_PORT="$2" ;;
    --domain)
      APP_DOMAIN="$2"
      OPT_DOMAIN_GIVEN=1
      ;;
    --email) APP_EMAIL="$2" ;;
    --host) APP_HOST="$2" ;;
  esac
}

# The domain in lower case without scheme, path or final dot; fails when it
# is not a valid domain name.
normalise_domain() {
  local d="${1,,}" label
  local -a labels
  d="${d#http://}"
  d="${d#https://}"
  d="${d%%/*}"
  d="${d%.}"
  [ "${#d}" -ge 4 ] && [ "${#d}" -le 253 ] || return 1
  case "$d" in *.*) ;; *) return 1 ;; esac
  IFS=. read -r -a labels <<<"$d"
  for label in "${labels[@]}"; do
    [[ $label =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || return 1
  done
  [[ ${d##*.} =~ [a-z] ]] || return 1
  case "$d" in *..*) return 1 ;; esac
  printf '%s' "$d"
}

valid_email() {
  local re='^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,190}\.[A-Za-z]{2,24}$'
  [[ $1 =~ $re ]]
}

valid_host() {
  local v4='^[0-9]{1,3}(\.[0-9]{1,3}){3}$' v6='^[0-9A-Fa-f:.]{2,45}$'
  if [[ $1 =~ $v4 ]]; then return 0; fi
  if [[ $1 == *:* ]] && [[ $1 =~ $v6 ]]; then return 0; fi
  normalise_domain "$1" >/dev/null
}

check_options() {
  local d
  if [ -n "$APP_PORT" ]; then
    case "$APP_PORT" in
      *[!0-9]*) die "--port must be a number from 1 to 65535 (not \"$APP_PORT\")." ;;
    esac
    if [ "${#APP_PORT}" -gt 5 ] || [ "$((10#$APP_PORT))" -lt 1 ] || [ "$((10#$APP_PORT))" -gt 65535 ]; then
      die "--port must be a number from 1 to 65535 (not \"$APP_PORT\")."
    fi
    APP_PORT="$((10#$APP_PORT))"
    if app_has "$APP_ID" fixedport; then
      say "Note: $APP_NAME always uses port 8000 (its own installer sets it), so --port is left out."
      APP_PORT=""
    fi
  fi
  if [ -n "$APP_DOMAIN" ]; then
    app_has "$APP_ID" domain || die "velo-apps does not serve $APP_NAME on a domain, so --domain does not apply to it. Run the same command without --domain."
    d="$(normalise_domain "$APP_DOMAIN")" || die "\"$APP_DOMAIN\" is not a valid domain name. Use a name like cloud.example.com, without http:// or a path."
    APP_DOMAIN="$d"
    case "$APP_PORT" in
      80|443) die "With --domain, ports 80 and 443 serve HTTPS for the domain, so --port must be another port (or leave it out)." ;;
    esac
  fi
  if [ -n "$APP_EMAIL" ] && ! valid_email "$APP_EMAIL"; then
    die "\"$APP_EMAIL\" is not a valid e-mail address."
  fi
  if [ -n "$APP_HOST" ] && ! valid_host "$APP_HOST"; then
    die "--host must be an IP address or a host name (not \"$APP_HOST\")."
  fi
}

# The options of the last run are kept, so running `install <app>` again with
# no options repairs the app the way it was set up. Options given on the
# command line win; a new --domain also drops the port saved for the old
# setup.
save_options() {
  mkdir -p "$STATE_DIR"
  {
    printf 'PORT=%s\n' "$APP_PORT"
    printf 'DOMAIN=%s\n' "$APP_DOMAIN"
    printf 'EMAIL=%s\n' "$APP_EMAIL"
    printf 'HOST=%s\n' "$APP_HOST"
    printf 'EULA=%s\n' "$APP_EULA"
  } > "$STATE_DIR/options.tmp"
  mv -f "$STATE_DIR/options.tmp" "$STATE_DIR/options"
}

load_options() {
  local f="$STATE_DIR/options" k v port="" domain="" email="" host="" eula=""
  [ -r "$f" ] || return 0
  while IFS='=' read -r k v; do
    case "$k" in
      PORT) port="$v" ;;
      DOMAIN) domain="$v" ;;
      EMAIL) email="$v" ;;
      HOST) host="$v" ;;
      EULA) eula="$v" ;;
    esac
  done < "$f"
  if [ "$OPT_DOMAIN_GIVEN" = 0 ]; then APP_DOMAIN="$domain"; fi
  if [ -z "$APP_PORT" ] && [ "$APP_DOMAIN" = "$domain" ]; then APP_PORT="$port"; fi
  [ -n "$APP_EMAIL" ] || APP_EMAIL="$email"
  [ -n "$APP_HOST" ] || APP_HOST="$host"
  [ -n "$APP_EULA" ] || APP_EULA="$eula"
}

# ---------------------------------------------------------------------------
# The system
# ---------------------------------------------------------------------------

detect_os() {
  local info
  [ -r /etc/os-release ] || fail "This server's system could not be identified (there is no /etc/os-release)."
  # shellcheck disable=SC1091
  info="$(. /etc/os-release && printf '%s|%s|%s|%s|%s' "${ID:-}" "${ID_LIKE:-}" "${VERSION_CODENAME:-}" "${UBUNTU_CODENAME:-}" "${PRETTY_NAME:-an unknown system}")"
  IFS='|' read -r OS_ID OS_LIKE OS_CODENAME OS_UBUNTU_CODENAME OS_PRETTY <<<"$info"
  case " $OS_ID $OS_LIKE " in
    *" debian "*|*" ubuntu "*) OS_FAMILY=debian ;;
    *" rhel "*|*" fedora "*|*" centos "*) OS_FAMILY=rhel ;;
    *) fail "$APP_NAME needs Debian, Ubuntu or a Red Hat family system (RHEL, AlmaLinux, Rocky Linux, CentOS Stream, Fedora). This server runs $OS_PRETTY." ;;
  esac
}

# A brand-new cloud server may still be running its first-boot setup
# (cloud-init installs updates); installing at the same time would fight over
# the package manager. Waits only while cloud-init is actually running.
wait_for_boot() {
  command -v cloud-init >/dev/null 2>&1 || return 0
  case "$(cloud-init status 2>/dev/null || true)" in
    *running*) ;;
    *) return 0 ;;
  esac
  step 3 "Waiting for the server's first start-up (cloud-init) to finish"
  timeout 900 cloud-init status --wait >/dev/null 2>&1 || true
}

pkg_install() {
  if [ "$OS_FAMILY" = debian ]; then
    if [ "$APT_UPDATED" = 0 ]; then
      apt-get -o DPkg::Lock::Timeout=900 update -qq
      APT_UPDATED=1
    fi
    apt-get -o DPkg::Lock::Timeout=900 install -y -qq --no-install-recommends "$@"
  else
    dnf -y -q install "$@"
  fi
}

# need_cmd <command> <package that has it>
need_cmd() {
  command -v "$1" >/dev/null 2>&1 || pkg_install "$2"
}

base_tools() {
  need_cmd curl curl
  if [ "$OS_FAMILY" = debian ]; then
    need_cmd ss iproute2
  else
    need_cmd ss iproute
  fi
}

in_container() {
  command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -c -q
}

# Docker CE from Docker's own apt repository (docs.docker.com/engine/install).
# When that repository has no packages for this release yet, the system's own
# Docker packages are used instead.
install_docker_debian() {
  local dist codename list=/etc/apt/sources.list.d/docker.list added=0
  case " $OS_ID $OS_LIKE " in
    *" ubuntu "*)
      dist=ubuntu
      codename="${OS_UBUNTU_CODENAME:-$OS_CODENAME}"
      ;;
    *" raspbian "*)
      dist=raspbian
      codename="$OS_CODENAME"
      ;;
    *)
      dist=debian
      codename="$OS_CODENAME"
      ;;
  esac
  pkg_install ca-certificates curl
  if ! grep -rqs 'download.docker.com' /etc/apt/sources.list /etc/apt/sources.list.d/; then
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/$dist/gpg" -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' "$(dpkg --print-architecture)" "$dist" "$codename" > "$list"
    added=1
  fi
  if apt-get -o DPkg::Lock::Timeout=900 update -qq &&
    apt-get -o DPkg::Lock::Timeout=900 install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; then
    return 0
  fi
  echo "Docker's repository has no packages for $OS_PRETTY: using the system's own Docker packages."
  if [ "$added" = 1 ]; then rm -f "$list"; fi
  apt-get -o DPkg::Lock::Timeout=900 update -qq || true
  apt-get -o DPkg::Lock::Timeout=900 install -y -qq docker.io ||
    fail "Docker could not be installed, from Docker's repository or from this system's own packages. Details: $LOG_FILE"
}

# Docker CE from Docker's own dnf repository.
install_docker_rhel() {
  local repo=rhel
  case "$OS_ID" in
    fedora) repo=fedora ;;
    centos) repo=centos ;;
  esac
  if [ ! -f /etc/yum.repos.d/docker-ce.repo ]; then
    pkg_install dnf-plugins-core
    dnf config-manager --add-repo "https://download.docker.com/linux/$repo/docker-ce.repo" ||
      dnf config-manager addrepo --from-repofile="https://download.docker.com/linux/$repo/docker-ce.repo"
  fi
  pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin ||
    fail "Docker could not be installed from Docker's repository. Podman's packages (podman, buildah, runc) can stand in its way on this family of systems. Details: $LOG_FILE"
}

ensure_docker() {
  step 10 "Checking Docker"
  if command -v docker >/dev/null 2>&1 && docker --version 2>/dev/null | grep -qi podman; then
    fail "The docker command on this server is Podman's (podman-docker), and these apps need Docker itself. Remove podman-docker (dnf remove podman-docker), then run the same command again: velo-apps then installs Docker from Docker's own repository."
  fi
  if ! command -v docker >/dev/null 2>&1; then
    step 10 "Installing Docker from Docker's official repository"
    if [ "$OS_FAMILY" = debian ]; then install_docker_debian; else install_docker_rhel; fi
  fi
  if ! docker compose version >/dev/null 2>&1; then
    pkg_install docker-compose-plugin || pkg_install docker-compose-v2 || pkg_install docker-compose || true
  fi
  docker compose version >/dev/null 2>&1 ||
    fail "Docker is installed, but its Compose plugin is missing and could not be installed. Install docker-compose-plugin (docs.docker.com/compose/install/linux), then run the same command again."
  systemctl enable --now docker >/dev/null 2>&1 || true
  local _
  for _ in $(seq 1 60); do
    if docker info >/dev/null 2>&1; then return 0; fi
    sleep 2
  done
  if in_container; then
    fail "Docker did not start inside this container. The container needs Docker support from its host: on Proxmox, the nesting and keyctl features (pct set <id> --features nesting=1,keyctl=1, then restart the container). Then run the same command again."
  fi
  fail "Docker did not start. Details: journalctl -u docker, and $LOG_FILE"
}

# ---------------------------------------------------------------------------
# Ports
# ---------------------------------------------------------------------------

port_busy() {
  local flags=-Hltn
  if [ "${2:-tcp}" = udp ]; then flags=-Hlun; fi
  [ -n "$(ss $flags "sport = :$1" 2>/dev/null || true)" ]
}

# The program listening on port $1, when ss can tell.
port_user() {
  ss -Hltnp "sport = :$1" 2>/dev/null | grep -o 'users:(("[^"]*"' | head -n 1 | cut -d'"' -f2 || true
}

# Whether a container of Docker Compose project $2 already holds port $1 (an
# earlier run of the same app).
project_holds_port() {
  command -v docker >/dev/null 2>&1 || return 1
  local c
  for c in $(docker ps -q --filter "label=com.docker.compose.project=$2" 2>/dev/null || true); do
    if [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$c" 2>/dev/null || true)" = host ]; then return 0; fi
    if docker port "$c" 2>/dev/null | grep -Eq ":$1\$"; then return 0; fi
  done
  return 1
}

# need_port <port> <tcp|udp> <compose project that may hold it already> [fixed]
# A port the app is about to listen on must be free, unless this app (an
# earlier run) already holds it. "fixed": the app cannot use another port.
need_port() {
  port_busy "$1" "${2:-tcp}" || return 0
  if [ -n "${3:-}" ] && project_holds_port "$1" "$3"; then return 0; fi
  local who what="another program"
  who="$(port_user "$1")"
  if [ -n "$who" ]; then what="$who"; fi
  if [ "${4:-}" = fixed ]; then
    fail "$APP_NAME needs port $1 for itself, and $what already uses it on this server. Stop $what (or move it to another port), then run the same command again."
  fi
  fail "Port $1 is already used by $what on this server. Stop it, or pick another port with --port, then run the same command again."
}

# Sets APP_PORT to the port the app uses: --port, or the port of an earlier
# run; else $1 when it is free; else the first free of the ports after it
# (default: a few common alternatives), so a busy default never stops an
# install. $2: tcp or udp.
choose_port() {
  local default="$1" proto="${2:-tcp}" p
  shift
  [ $# -gt 0 ] && shift
  if [ -z "$APP_PORT" ]; then
    if [ $# -eq 0 ]; then set -- 8080 8088 8090 8888 9000 9090 10080; fi
    for p in "$default" "$@"; do
      if ! port_busy "$p" "$proto" || project_holds_port "$p" "$PROJECT"; then
        APP_PORT="$p"
        break
      fi
    done
    if [ -z "$APP_PORT" ]; then APP_PORT="$default"; fi
    if [ "$APP_PORT" != "$default" ]; then
      say "    Port $default is already in use on this server, so $APP_NAME uses port $APP_PORT."
    fi
  fi
  save_options
}

# Opens a port in the server's own firewall when firewalld or ufw is on.
# A firewall in front of the server (a cloud provider's) is not touched.
open_port() {
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --quiet --permanent --add-port="$1/$2" >/dev/null 2>&1 || true
    firewall-cmd --quiet --reload >/dev/null 2>&1 || true
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "$1/$2" >/dev/null 2>&1 || true
  fi
}

# ---------------------------------------------------------------------------
# Secrets: made on this server, kept on this server
# ---------------------------------------------------------------------------

gen_secret() {
  head -c 1024 /dev/urandom | tr -dc 'A-Za-z0-9' | cut -c "1-${1:-32}"
}

# The same value on every run of the script.
secret() {
  local f="$APP_DIR/.secrets/$1"
  mkdir -p "$APP_DIR/.secrets"
  chmod 700 "$APP_DIR/.secrets"
  if [ ! -s "$f" ]; then
    gen_secret "${2:-32}" > "$f"
    chmod 600 "$f"
  fi
  cat "$f"
}

# Like secret, with at least one capital letter, one small letter and one
# digit: some apps refuse a password without them.
strong_secret() {
  local f="$APP_DIR/.secrets/$1" p
  mkdir -p "$APP_DIR/.secrets"
  chmod 700 "$APP_DIR/.secrets"
  if [ ! -s "$f" ]; then
    while :; do
      p="$(gen_secret "${2:-24}")"
      case "$p" in *[A-Z]*) ;; *) continue ;; esac
      case "$p" in *[a-z]*) ;; *) continue ;; esac
      case "$p" in *[0-9]*) break ;; esac
    done
    printf '%s\n' "$p" > "$f"
    chmod 600 "$f"
  fi
  cat "$f"
}

# ---------------------------------------------------------------------------
# Addresses
# ---------------------------------------------------------------------------

# This server's address: --host, else the source address of its default
# route (worked out locally: nothing is sent), else the first address.
server_host() {
  if [ -n "$APP_HOST" ]; then
    printf '%s' "$APP_HOST"
    return 0
  fi
  local h
  h="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit }}' || true)"
  if [ -z "$h" ]; then
    h="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit }}' || true)"
  fi
  if [ -z "$h" ]; then h="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"; fi
  printf '%s' "${h:-127.0.0.1}"
}

url_host() {
  local h
  h="$(server_host)"
  case "$h" in
    *:*) printf '[%s]' "$h" ;;
    *) printf '%s' "$h" ;;
  esac
}

# http(s)://host[:port] for a port on this server.
url_for() {
  local scheme="$1" port="$2" u
  u="$scheme://$(url_host)"
  if { [ "$scheme" = http ] && [ "$port" != 80 ]; } || { [ "$scheme" = https ] && [ "$port" != 443 ]; }; then
    u="$u:$port"
  fi
  printf '%s' "$u"
}

# Private and shared ranges: such an address is not what the internet sees.
is_private_host() {
  case "$1" in
    10.*|192.168.*|127.*|169.254.*) return 0 ;;
    172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
    100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0 ;;
    [Ff][CcDd]*:*|[Ff][Ee]80:*|::1) return 0 ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Docker Compose and going public
# ---------------------------------------------------------------------------

compose_up() {
  local dir="$1"
  step "$2" "$3"
  (cd "$dir" && docker compose -p "$PROJECT" pull -q && docker compose -p "$PROJECT" up -d --remove-orphans)
}

wait_http() {
  local end=$(($(date +%s) + $2))
  while [ "$(date +%s)" -lt "$end" ]; do
    if curl -ks -o /dev/null --max-time 5 "$1"; then return 0; fi
    sleep 3
  done
  return 1
}

# A web app starts on 127.0.0.1 only ("127.0.0.1:<port>:..." in its compose
# file), so nobody on the internet reaches it before its admin account
# exists. Once the script has made that account, this puts the port on every
# address and applies the change. $1: the port, $2: http or https, $3: the
# compose file (default $APP_DIR/compose.yaml).
go_public() {
  local file="${3:-$APP_DIR/compose.yaml}"
  step 88 "Opening $APP_NAME to the internet"
  sed -i "s|127\\.0\\.0\\.1:$1:|$1:|" "$file"
  (cd "$(dirname "$file")" && docker compose -p "$PROJECT" up -d --remove-orphans)
  open_port "$1" tcp
  wait_http "$2://127.0.0.1:$1/" 180 || true
}

# Serves the app on APP_DOMAIN over HTTPS (ports 80 and 443) through one
# shared Caddy, which gets the certificate by itself once the domain points
# at this server. $1: the port the app listens on at 127.0.0.1.
use_domain() {
  need_port 80 tcp velo-caddy fixed
  need_port 443 tcp velo-caddy fixed
  step 85 "Setting up HTTPS for $APP_DOMAIN"
  mkdir -p "$CADDY_DIR/sites"
  printf '%s {\n\treverse_proxy 127.0.0.1:%s\n}\n' "$APP_DOMAIN" "$1" > "$CADDY_DIR/sites/$APP_ID.caddy"
  if [ ! -f "$CADDY_DIR/Caddyfile" ]; then
    {
      if [ -n "$APP_EMAIL" ]; then printf '{\n\temail %s\n}\n' "$APP_EMAIL"; fi
      echo "import sites/*.caddy"
    } > "$CADDY_DIR/Caddyfile"
  fi
  cat > "$CADDY_DIR/compose.yaml" <<EOF
services:
  caddy:
    image: caddy:2
    container_name: velo-caddy
    restart: unless-stopped
    network_mode: host
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./sites:/etc/caddy/sites:ro
      - caddy_data:/data
      - caddy_config:/config
volumes:
  caddy_data: {}
  caddy_config: {}
EOF
  (cd "$CADDY_DIR" && docker compose -p velo-caddy up -d)
  docker exec velo-caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || docker restart velo-caddy >/dev/null
  open_port 80 tcp
  open_port 443 tcp
}

# Takes the app's domain out of the shared Caddy (uninstall). Caddy stops
# when no domain is left; its certificates stay in its volume.
drop_domain() {
  [ -f "$CADDY_DIR/sites/$APP_ID.caddy" ] || return 0
  rm -f "$CADDY_DIR/sites/$APP_ID.caddy"
  if ls "$CADDY_DIR"/sites/*.caddy >/dev/null 2>&1; then
    docker exec velo-caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || docker restart velo-caddy >/dev/null 2>&1 || true
  else
    (cd "$CADDY_DIR" && docker compose -p velo-caddy down) || true
  fi
}

# Stops and removes the app's containers; with $2 = 1 its volumes too.
# $1: the folder of its compose file.
compose_remove() {
  command -v docker >/dev/null 2>&1 || return 0
  local v
  if [ -f "$1/compose.yaml" ] || [ -f "$1/compose.yml" ]; then
    (cd "$1" && docker compose -p "$PROJECT" down --remove-orphans) || true
  fi
  for v in $(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null || true); do
    docker rm -f "$v" >/dev/null || true
  done
  for v in $(docker network ls -q --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null || true); do
    docker network rm "$v" >/dev/null 2>&1 || true
  done
  if [ "$2" = 1 ]; then
    for v in $(docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null || true); do
      docker volume rm "$v" >/dev/null || true
    done
  fi
}

app_volumes() {
  command -v docker >/dev/null 2>&1 || return 0
  docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null | paste -sd, - | sed 's/,/, /g' || true
}

# The login and where things are, for root only. Text on stdin.
write_info() {
  local old
  old="$(umask)"
  umask 077
  {
    echo "$APP_NAME, installed with velo-apps $VELO_VERSION ($(date -u '+%Y-%m-%d %H:%M UTC'))"
    echo
    cat
  } > "$INFO_FILE.tmp"
  mv -f "$INFO_FILE.tmp" "$INFO_FILE"
  chmod 600 "$INFO_FILE"
  umask "$old"
}

# ---------------------------------------------------------------------------
# One install, start to finish
# ---------------------------------------------------------------------------

human_mb() {
  awk -v m="$1" 'BEGIN { if (m < 1024) printf "%d MB", m; else printf "%.1f GB", m / 1024 }'
}

# Says so when the server is smaller than the app's recommendation. It never
# blocks: the app installs anyway.
resource_notes() {
  local ram disk mem_mb free_mb
  ram="$(app_field "$APP_ID" 4)"
  disk="$(app_field "$APP_ID" 5)"
  mem_mb="$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null || echo 0)"
  if [ "${mem_mb:-0}" -gt 0 ] && [ "$mem_mb" -lt $((ram * 1024 * 9 / 10)) ]; then
    say "Note: $APP_NAME is recommended $ram GB of memory and this server has $(human_mb "$mem_mb"). It installs anyway, but it may be slow."
  fi
  free_mb="$(df -Pm /var/lib 2>/dev/null | awk 'NR == 2 {print $4}' || echo 0)"
  if [ "${free_mb:-0}" -gt 0 ] && [ "$free_mb" -lt $((disk * 1024 / 2)) ]; then
    say "Note: $APP_NAME is recommended $disk GB of disk and this server has $(human_mb "$free_mb") free. It installs anyway, but it may run out of space."
  fi
}

accept_eula() {
  app_has "$APP_ID" eula || return 0
  [ "$APP_EULA" = yes ] && return 0
  if have_tty; then
    printf '%s\n' "Installing $APP_NAME means accepting the Minecraft End User License Agreement: https://aka.ms/MinecraftEULA" >/dev/tty
    case "$(ask 'Do you accept it? [y/N] ')" in
      [Yy]*) APP_EULA=yes ;;
      *) die "Nothing was installed: the Minecraft EULA was not accepted." ;;
    esac
  else
    die "Installing $APP_NAME means accepting the Minecraft End User License Agreement (https://aka.ms/MinecraftEULA). Once you have read it, run the same command with --accept-eula."
  fi
}

# run_install <app> [options]: velo-apps.sh runs it in a subshell, a script in
# apps/ runs it directly. Output goes to the install log; the terminal shows
# the steps and, at the end, the login.
run_install() {
  app_context "${1:-}"
  shift
  parse_install_flags "$@"
  check_options
  need_root
  mkdir -p "$STATE_DIR" "$VELO_INFO" "$APP_DIR"
  chmod 700 "$VELO_STATE" "$STATE_DIR" "$VELO_INFO"
  chmod 755 "$VELO_HOME" "$APP_DIR"
  load_options
  check_options
  accept_eula
  if command -v flock >/dev/null 2>&1; then
    exec 9>"$STATE_DIR/lock"
    flock -n 9 || die "$APP_NAME is already being installed by another velo-apps run on this server. Let it finish, then check: velo-apps.sh status"
  fi
  say ""
  say "velo-apps $VELO_VERSION: installing $APP_NAME (usually about $(app_field "$APP_ID" 6) minutes)."
  say "Every detail goes to $LOG_FILE"
  resource_notes
  say ""
  exec </dev/null
  {
    echo
    echo "=== $(date -u '+%Y-%m-%d %H:%M:%S UTC') velo-apps $VELO_VERSION: install $APP_ID (port: ${APP_PORT:-default}, domain: ${APP_DOMAIN:-none})"
  } >>"$LOG_FILE"
  chmod 600 "$LOG_FILE"
  exec >>"$LOG_FILE" 2>&1
  VELO_LOGGING=1
  trap 'on_error $LINENO' ERR
  detect_os
  step 2 "Getting ready"
  wait_for_boot
  base_tools
  save_options
  "install_${APP_ID//-/_}"
  set_status "done" 100 "Ready"
  echo "=== ready"
  trap - ERR
  finish_install
}

finish_install() {
  local h
  exec 1>&3 2>&4
  VELO_LOGGING=0
  echo
  echo "==> $APP_NAME is ready."
  echo
  cat "$INFO_FILE"
  echo
  echo "These details are kept in $INFO_FILE (only root can read it)."
  echo "Run the same command again at any time to repair it: your data and login are kept."
  if [ -z "$APP_DOMAIN" ] && [ -z "$APP_HOST" ] && [ "$APP_ID" != coolify ]; then
    h="$(server_host)"
    if is_private_host "$h"; then
      echo
      echo "Note: $h is a private address. If the internet reaches this server on another (public) address,"
      echo "use that one instead. To write it in your login file, run the same command again with --host <public address>."
    fi
  fi
  echo "Cannot reach it? If your provider has its own firewall, allow the port there too."
}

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

# WireGuard VPN, with a first device ready to import (config file and QR
# code). Runs on the host itself (kernel module), not in Docker.
#
# The keys are made on this server. An existing /etc/wireguard/wg0.conf that
# velo-apps did not write is left alone.

WG_CONF=/etc/wireguard/wg0.conf
WG_MARK="# Written by velo-apps."

install_wireguard() {
  if in_container; then
    fail "WireGuard needs a virtual machine or a dedicated server: it does not run inside a container (it needs its kernel module)."
  fi
  if [ -s "$WG_CONF" ] && ! grep -qF "$WG_MARK" "$WG_CONF"; then
    fail "This server already has a WireGuard setup ($WG_CONF) made outside velo-apps, so velo-apps leaves it as it is."
  fi
  step 15 "Installing WireGuard"
  if [ "$OS_FAMILY" = debian ]; then
    pkg_install wireguard-tools iptables qrencode
  else
    pkg_install wireguard-tools ||
      fail "WireGuard's tools (wireguard-tools) could not be installed from this system's package sources. On RHEL 8 and its rebuilds, enable EPEL first (dnf install epel-release), then run the same command again."
    pkg_install iptables-nft || pkg_install iptables || true
    pkg_install qrencode || true
  fi
  modprobe wireguard 2>/dev/null || true
  local port iface spriv spub cpriv cpub psk zone
  iface="$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"
  if [ -z "$iface" ]; then iface="$(ip -6 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"; fi
  [ -n "$iface" ] || fail "This server has no default route, so the VPN would have nowhere to send traffic."
  step 40 "Creating the VPN keys"
  mkdir -p /etc/wireguard
  chmod 700 /etc/wireguard
  if [ -s "$WG_CONF" ]; then
    port="$(awk -F' *= *' '/^ListenPort/ {print $2; exit}' "$WG_CONF")"
    if [ -n "$APP_PORT" ] && [ "$APP_PORT" != "$port" ]; then
      say "    The VPN already listens on port $port and your devices use it, so it stays there."
    fi
    APP_PORT="$port"
    save_options
  else
    choose_port 51820 udp 51821 51822 51823 51824
    port="$APP_PORT"
    need_port "$port" udp ""
    spriv="$(wg genkey)"
    spub="$(printf '%s' "$spriv" | wg pubkey)"
    cpriv="$(wg genkey)"
    cpub="$(printf '%s' "$cpriv" | wg pubkey)"
    psk="$(wg genpsk)"
    umask 077
    cat > "$WG_CONF" <<EOF
$WG_MARK Add devices with more [Peer] blocks (AllowedIPs 10.8.0.3/32, ...).
[Interface]
Address = 10.8.0.1/24, fd42:8:0::1/64
ListenPort = $port
PrivateKey = $spriv
PostUp = iptables -t nat -A POSTROUTING -s 10.8.0.0/24 -o $iface -j MASQUERADE; iptables -A FORWARD -i wg0 -j ACCEPT; iptables -A FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; ip6tables -t nat -A POSTROUTING -s fd42:8:0::/64 -o $iface -j MASQUERADE || true
PostDown = iptables -t nat -D POSTROUTING -s 10.8.0.0/24 -o $iface -j MASQUERADE; iptables -D FORWARD -i wg0 -j ACCEPT; iptables -D FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; ip6tables -t nat -D POSTROUTING -s fd42:8:0::/64 -o $iface -j MASQUERADE || true

# First device
[Peer]
PublicKey = $cpub
PresharedKey = $psk
AllowedIPs = 10.8.0.2/32, fd42:8:0::2/128
EOF
    cat > "$VELO_INFO/wireguard-client.conf" <<EOF
[Interface]
PrivateKey = $cpriv
Address = 10.8.0.2/32, fd42:8:0::2/128
DNS = 1.1.1.1, 9.9.9.9

[Peer]
PublicKey = $spub
PresharedKey = $psk
Endpoint = $(url_host):$port
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
    umask 022
    chmod 600 "$WG_CONF" "$VELO_INFO/wireguard-client.conf"
  fi
  step 70 "Starting the VPN"
  cat > /etc/sysctl.d/99-velo-apps-wireguard.conf <<EOF
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
net.ipv6.conf.$iface.accept_ra = 2
EOF
  sysctl --system >/dev/null 2>&1 || true
  # firewalld forwards nothing between interfaces by default: let the VPN's
  # traffic in (wg0 in the trusted zone) and out (masquerade on the zone of
  # the internet side). Uninstall takes back what was added here.
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    zone="$(firewall-cmd --get-zone-of-interface="$iface" 2>/dev/null || firewall-cmd --get-default-zone)"
    if ! firewall-cmd --quiet --zone="$zone" --query-masquerade && firewall-cmd --quiet --permanent --zone="$zone" --add-masquerade; then
      echo "$zone" > "$STATE_DIR/firewalld-masquerade"
    fi
    firewall-cmd --quiet --permanent --zone=trusted --add-interface=wg0 >/dev/null 2>&1 || true
    firewall-cmd --quiet --reload || true
  fi
  systemctl enable wg-quick@wg0 >/dev/null 2>&1 || true
  systemctl restart wg-quick@wg0
  open_port "$port" udp
  if command -v qrencode >/dev/null 2>&1; then
    qrencode -t ansiutf8 < "$VELO_INFO/wireguard-client.conf" > "$VELO_INFO/wireguard-client.qr.txt" || true
    qrencode -o "$VELO_INFO/wireguard-client.png" < "$VELO_INFO/wireguard-client.conf" || true
  fi
  write_info <<EOF
Server:    $(url_host):$port (UDP)
Device 1:  $VELO_INFO/wireguard-client.conf
QR code:   cat $VELO_INFO/wireguard-client.qr.txt   (scan it with the WireGuard phone app)

Your first device's config:

$(cat "$VELO_INFO/wireguard-client.conf")
EOF
}

# $1 = 1: also delete the keys and the device configs.
uninstall_wireguard() {
  local zone
  systemctl disable --now wg-quick@wg0 >/dev/null 2>&1 || true
  rm -f /etc/sysctl.d/99-velo-apps-wireguard.conf
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --quiet --permanent --zone=trusted --remove-interface=wg0 >/dev/null 2>&1 || true
    if [ -s "$STATE_DIR/firewalld-masquerade" ]; then
      zone="$(cat "$STATE_DIR/firewalld-masquerade")"
      firewall-cmd --quiet --permanent --zone="$zone" --remove-masquerade >/dev/null 2>&1 || true
      rm -f "$STATE_DIR/firewalld-masquerade"
    fi
    firewall-cmd --quiet --reload >/dev/null 2>&1 || true
  fi
  if [ "$1" = 1 ]; then
    if [ -f "$WG_CONF" ] && grep -qF "$WG_MARK" "$WG_CONF"; then rm -f "$WG_CONF"; fi
    rm -f "$VELO_INFO"/wireguard-client.conf "$VELO_INFO"/wireguard-client.qr.txt "$VELO_INFO"/wireguard-client.png
  fi
}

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

# velo-apps.sh: the menu and the commands (install, list, status, uninstall).
# tools/build.sh puts this after src/common.sh and every app in src/apps/.

# The one line about who makes velo-apps, shown in the menu and the help.
VELO_TAGLINE="velo-apps by VeloRDP - or get it pre-installed on a VeloRDP server in one click (velordp.cloud)"

usage() {
  cat <<EOF
velo-apps $VELO_VERSION: install popular self-hosted apps on this server with one command.
$VELO_TAGLINE

Usage:
  velo-apps.sh                          Open the menu and pick an app.
  velo-apps.sh install <app> [options]  Install an app (run it again to repair it).
  velo-apps.sh list                     The apps, with their recommended sizes.
  velo-apps.sh status                   What is installed, and whether it runs.
  velo-apps.sh uninstall <app> [--purge] [--yes]
                                        Stop and remove an app. Its data is kept
                                        unless you add --purge.

Install options:
EOF
  install_options_help
  cat <<EOF

Uninstall options:
  --purge           Also delete the app's data, passwords and login file.
                    This cannot be undone.
  --yes             Do not ask for confirmation.

Apps: $VELO_APP_IDS

From the web:
  curl -sL https://velordp.cloud/apps.sh | sudo bash
  curl -sL https://velordp.cloud/apps.sh | sudo bash -s -- install wordpress --domain blog.example.com

Source and help: $VELO_REPO
EOF
}

recommended_text() {
  printf '%s vCPU, %s GB RAM, %s GB disk' "$(app_field "$1" 3)" "$(app_field "$1" 4)" "$(app_field "$1" 5)"
}

cmd_list() {
  local id name vcpu ram disk ports
  printf '%-20s %-22s %-5s %-7s %-8s %s\n' APP NAME VCPU RAM DISK PORTS
  for id in $VELO_APP_IDS; do
    IFS='|' read -r name _ vcpu ram disk _ ports _ <<<"$(app_meta "$id")"
    printf '%-20s %-22s %-5s %-7s %-8s %s\n' "$id" "$name" "$vcpu" "$ram GB" "$disk GB" "$ports"
  done
  printf '\nRecommended size for each app on its own: apps on one server add up.\n'
  printf 'Install one with: velo-apps.sh install <app>    (options: velo-apps.sh help)\n'
}

# installing, interrupted, failed, uninstalled, running, partly, stopped, or
# nothing when velo-apps never installed the app here. Needs app_context.
app_state() {
  local word _rest
  [ -f "$STATE_DIR/status" ] || return 0
  read -r word _rest < "$STATE_DIR/status" || true
  case "$word" in
    running)
      if command -v flock >/dev/null 2>&1 && [ -e "$STATE_DIR/lock" ] && ! flock -n "$STATE_DIR/lock" true; then
        echo installing
      else
        echo interrupted
      fi
      ;;
    failed) echo failed ;;
    removed) echo uninstalled ;;
    done) app_runtime ;;
    *) echo unknown ;;
  esac
}

app_runtime() {
  local all up
  case "$APP_ID" in
    wireguard)
      if systemctl is-active --quiet wg-quick@wg0; then echo running; else echo stopped; fi
      return 0
      ;;
    coolify)
      if [ "$(docker inspect -f '{{.State.Running}}' coolify 2>/dev/null || true)" = true ]; then echo running; else echo stopped; fi
      return 0
      ;;
  esac
  all="$( (docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null || true) | wc -l)"
  up="$( (docker ps -q --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null || true) | wc -l)"
  if [ "$up" -gt 0 ] && [ "$up" -ge "$all" ]; then
    echo running
  elif [ "$up" -gt 0 ]; then
    echo partly
  else
    echo stopped
  fi
}

# The address line of the login file (Open, Site, Admin, Address or Server).
app_address() {
  [ -r "$INFO_FILE" ] || return 0
  awk '/^(Open|Site|Admin|Address|Server): / { sub(/^[A-Za-z]+: +/, ""); print; exit }' "$INFO_FILE"
}

cmd_status() {
  need_root
  local id state text any=0 _w _p
  for id in $VELO_APP_IDS; do
    app_context "$id"
    state="$(app_state)"
    [ -n "$state" ] || continue
    if [ "$any" = 0 ]; then printf '%-20s %-12s %s\n' APP STATE DETAILS; fi
    any=1
    text=""
    read -r _w _p text < "$STATE_DIR/status" || true
    case "$state" in
      running) text="$(app_address)  (login: $INFO_FILE)" ;;
      partly) text="some of its containers are stopped. See: docker compose -p $PROJECT ps -a" ;;
      stopped) text="installed, not running. To start it again: velo-apps.sh install $id" ;;
      installing) text="install in progress: $text" ;;
      interrupted) text="the install stopped while: $text. To finish it: velo-apps.sh install $id" ;;
      failed) text="$text  To try again: velo-apps.sh install $id" ;;
      uninstalled) text="data kept. To bring it back: velo-apps.sh install $id" ;;
    esac
    printf '%-20s %-12s %s\n' "$id" "$state" "$text"
  done
  if [ "$any" = 0 ]; then
    say "No apps are installed with velo-apps on this server yet. To install one, run velo-apps.sh with no arguments."
  fi
}

# What uninstalling (with $1 = 1: purging) the current app affects.
uninstall_plan() {
  local vols
  vols="$(app_volumes)"
  if [ "$1" = 1 ]; then
    say "This stops $APP_NAME and deletes it with all of its data:"
    [ -z "$vols" ] || say "  - its Docker volumes: $vols"
    case "$APP_ID" in
      wireguard) say "  - the VPN keys in /etc/wireguard/wg0.conf and your device configs: devices lose the VPN for good" ;;
      coolify) say "  - Coolify's database and /data/coolify (apps you deployed with it keep running as their own containers)" ;;
    esac
    say "  - its settings and passwords: $APP_DIR"
    say "  - your login file $INFO_FILE and its status in $STATE_DIR"
    say "This cannot be undone. Docker itself and every other app stay as they are."
  else
    say "This stops $APP_NAME and removes its containers."
    case "$APP_ID" in
      wireguard) say "The VPN stops, so connected devices lose it until you install it again." ;;
      coolify) say "Apps you deployed with Coolify are their own containers and keep running." ;;
    esac
    say "Kept, so that \"velo-apps.sh install $APP_ID\" brings it back as it was:"
    [ -z "$vols" ] || say "  - its data (Docker volumes: $vols)"
    case "$APP_ID" in
      wireguard) say "  - the VPN keys (/etc/wireguard/wg0.conf) and your device configs" ;;
      coolify) say "  - Coolify's database and /data/coolify" ;;
    esac
    say "  - its settings and passwords: $APP_DIR"
    say "  - your login: $INFO_FILE"
    say "Docker itself and every other app stay as they are."
  fi
}

do_uninstall() {
  local purge="$1" hook="uninstall_${APP_ID//-/_}"
  if declare -F "$hook" >/dev/null; then
    "$hook" "$purge"
  else
    compose_remove "$APP_DIR" "$purge"
  fi
  drop_domain
  if [ "$purge" = 1 ]; then
    rm -rf "$APP_DIR" "$STATE_DIR"
    rm -f "$INFO_FILE"
  else
    set_status removed 0 "Uninstalled, data kept"
  fi
}

cmd_uninstall() {
  local id="" purge=0 yes=0 answer
  while [ $# -gt 0 ]; do
    case "$1" in
      --purge) purge=1 ;;
      -y|--yes) yes=1 ;;
      -*) die "Unknown option: $1 (see: velo-apps.sh help)" ;;
      *)
        [ -z "$id" ] || die "Uninstall one app at a time."
        id="$1"
        ;;
    esac
    shift
  done
  [ -n "$id" ] || die "Which app? For example: velo-apps.sh uninstall wordpress"
  app_context "$id"
  need_root
  if [ ! -d "$STATE_DIR" ] && [ ! -d "$APP_DIR" ]; then
    say "$APP_NAME was not installed with velo-apps on this server, so there is nothing to uninstall."
    return 0
  fi
  if [ "$purge" = 0 ] && [ "$(app_state)" = uninstalled ]; then
    say "$APP_NAME is already uninstalled; its data is kept. To delete that too: velo-apps.sh uninstall $id --purge"
    return 0
  fi
  uninstall_plan "$purge"
  say ""
  if [ "$yes" = 0 ]; then
    have_tty || die "There is no terminal to confirm on: add --yes to go ahead."
    if [ "$purge" = 1 ]; then
      answer="$(ask "To delete $APP_NAME and its data, type $id: ")"
      if [ "$answer" != "$id" ]; then
        say "Nothing was changed."
        return 0
      fi
    else
      answer="$(ask "Uninstall $APP_NAME and keep its data? [y/N] ")"
      case "$answer" in
        [Yy]*) ;;
        *)
          say "Nothing was changed."
          return 0
          ;;
      esac
    fi
  fi
  (do_uninstall "$purge")
  if [ "$purge" = 1 ]; then
    say "Done: $APP_NAME and its data are deleted."
  else
    say "Done: $APP_NAME is uninstalled and its data is kept. To bring it back: velo-apps.sh install $id"
  fi
  if [ "$APP_ID" != wireguard ] && [ "$APP_ID" != coolify ]; then
    say "Firewall rules opened for it are left as they are; nothing listens there now."
  fi
}

# Asks for a domain until it is valid or skipped; prints it (or nothing).
ask_domain() {
  local raw d
  while :; do
    raw="$(ask "Domain for HTTPS, already pointing at this server (optional, press Enter to skip): ")"
    [ -n "$raw" ] || return 0
    if d="$(normalise_domain "$raw")"; then
      printf '%s' "$d"
      return 0
    fi
    printf '%s\n' "  \"$raw\" is not a domain name like cloud.example.com. Try again, or press Enter to skip." >/dev/tty
  done
}

# Asks for an e-mail until it is valid or skipped; $1 is the question.
ask_email() {
  local raw
  while :; do
    raw="$(ask "$1")"
    [ -n "$raw" ] || return 0
    if valid_email "$raw"; then
      printf '%s' "$raw"
      return 0
    fi
    printf '%s\n' "  \"$raw\" is not an e-mail address like you@example.com. Try again, or press Enter to skip." >/dev/tty
  done
}

menu_install() {
  local id="$1" name summary minutes ports domain="" email="" answer
  local -a args=()
  app_context "$id"
  IFS='|' read -r name summary _ _ _ minutes ports _ <<<"$(app_meta "$id")"
  printf '\n%s: %s\nRecommended: %s. Ports: %s.\n\n' "$name" "$summary" "$(recommended_text "$id")" "$ports" >/dev/tty
  case "$(app_state)" in
    running|partly|stopped|failed|interrupted|uninstalled)
      answer="$(ask "$name was installed here before. Run its install again to repair or update it? Your data and login are kept. [Y/n] ")"
      case "$answer" in [Nn]*) say "Nothing was changed."; return 0 ;; esac
      (run_install "$id")
      return 0
      ;;
  esac
  if app_has "$id" domain; then domain="$(ask_domain)"; fi
  if [ "$id" = vaultwarden ]; then
    email="$(ask_email "Your e-mail: only this address may create an account (optional, press Enter to invite yourself later): ")"
  elif app_has "$id" email; then
    email="$(ask_email "Your e-mail, used as your login (optional, press Enter to use admin@example.com): ")"
  elif [ -n "$domain" ]; then
    email="$(ask_email "Your e-mail for notices about the HTTPS certificate (optional, press Enter to skip): ")"
  fi
  if app_has "$id" eula; then
    printf '%s\n' "Installing $name means accepting the Minecraft End User License Agreement: https://aka.ms/MinecraftEULA" >/dev/tty
    answer="$(ask "Do you accept it? [y/N] ")"
    case "$answer" in
      [Yy]*) args+=(--accept-eula) ;;
      *)
        say "Nothing was installed."
        return 0
        ;;
    esac
  fi
  if [ -n "$domain" ]; then args+=(--domain "$domain"); fi
  if [ -n "$email" ]; then args+=(--email "$email"); fi
  answer="$(ask "Install $name now? Docker is installed too if it is missing. Usually about $minutes minutes. [Y/n] ")"
  case "$answer" in
    [Nn]*)
      say "Nothing was installed."
      return 0
      ;;
  esac
  (run_install "$id" ${args[@]+"${args[@]}"})
}

menu() {
  local i id choice n mark
  need_root
  printf '\n%s\n\n' "$VELO_TAGLINE"
  printf 'Pick an app to install on this server. Each one gets its admin login made for you,\n'
  printf 'before it is reachable from the internet. Passwords are made here and stay here.\n\n'
  i=0
  for id in $VELO_APP_IDS; do
    i=$((i + 1))
    app_context "$id"
    mark=""
    case "$(app_state)" in
      running) mark="[installed]" ;;
      "") ;;
      *) mark="[$(app_state)]" ;;
    esac
    printf '  %2d) %-21s %-35s %s\n' "$i" "$(app_field "$id" 1)" "$(recommended_text "$id")" "$mark"
  done
  printf '\n   s) Status of installed apps\n   q) Quit\n\n'
  while :; do
    choice="$(ask 'Your choice (number or name): ')"
    case "$choice" in
      q|Q|quit|"") return 0 ;;
      s|S|status)
        cmd_status
        return 0
        ;;
    esac
    if is_app "$choice"; then
      menu_install "$choice"
      return 0
    fi
    case "$choice" in
      *[!0-9]*) ;;
      *)
        n=0
        for id in $VELO_APP_IDS; do
          n=$((n + 1))
          if [ "$n" = "$((10#$choice))" ]; then
            menu_install "$id"
            return 0
          fi
        done
        ;;
    esac
    printf '%s\n' "  Type a number from 1 to $i, an app name, s or q." >/dev/tty
  done
}

velo_main() {
  exec 3>&1 4>&2
  local cmd="${1:-}"
  case "$cmd" in
    "")
      if have_tty; then menu; else usage; fi
      ;;
    install)
      shift
      [ $# -ge 1 ] || die "Which app? For example: velo-apps.sh install wordpress (all of them: velo-apps.sh list)"
      (run_install "$@")
      ;;
    list | ls) cmd_list ;;
    status) cmd_status ;;
    uninstall | remove)
      shift
      cmd_uninstall "$@"
      ;;
    help | -h | --help) usage ;;
    version | --version) echo "velo-apps $VELO_VERSION" ;;
    *)
      if is_app "$cmd"; then
        shift
        (run_install "$cmd" "$@")
      else
        die "Unknown command: $cmd (see: velo-apps.sh help)"
      fi
      ;;
  esac
}

velo_main "$@"
