#!/usr/bin/env bash
# velo-apps: installs wireguard on this server, on its own.
# Usage: sudo bash wireguard.sh [--port N] [--domain NAME] [--email ADDRESS] [--host ADDRESS]   (more: --help)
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

# The entry point of a single-app script in apps/. tools/build.sh replaces
# wireguard with the app's id.

standalone_main() {
  exec 3>&1 4>&2
  case "${1:-}" in
    -h | --help | help)
      printf 'Installs %s on this server. Safe to run again: it keeps the data and login of an earlier run.\n\n' "$(app_field wireguard 1)"
      printf 'Usage: sudo bash wireguard.sh [options]\n\nOptions:\n'
      install_options_help
      printf '\nAll apps, status and uninstall: velo-apps.sh (%s)\n' "$VELO_REPO"
      return 0
      ;;
  esac
  run_install wireguard "$@"
}

standalone_main "$@"
