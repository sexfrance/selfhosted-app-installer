# shellcheck shell=bash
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
