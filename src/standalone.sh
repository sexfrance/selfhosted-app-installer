# shellcheck shell=bash
# The entry point of a single-app script in apps/. tools/build.sh replaces
# @APP_ID@ with the app's id.

standalone_main() {
  exec 3>&1 4>&2
  case "${1:-}" in
    -h | --help | help)
      printf 'Installs %s on this server. Safe to run again: it keeps the data and login of an earlier run.\n\n' "$(app_field @APP_ID@ 1)"
      printf 'Usage: sudo bash @APP_ID@.sh [options]\n\nOptions:\n'
      install_options_help
      printf '\nAll apps, status and uninstall: velo-apps.sh (%s)\n' "$VELO_REPO"
      return 0
      ;;
  esac
  run_install @APP_ID@ "$@"
}
