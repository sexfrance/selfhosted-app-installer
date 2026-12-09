# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-10

First public release.

### Added

- `velo-apps.sh`: a menu when run without arguments, and the commands
  `install <app>`, `list`, `status` and `uninstall <app>` (data kept unless
  `--purge`).
- Eleven apps: Docker + Portainer, WordPress, Nextcloud, Uptime Kuma, n8n,
  Vaultwarden, Minecraft (Java), WireGuard VPN, Nginx Proxy Manager, Coolify
  and Plausible Analytics CE. Each one also comes as a standalone script in
  `apps/`.
- Every web app gets its admin account before it is reachable from the
  internet. Passwords are generated on the server and kept in
  `/root/velo-apps/<app>.txt`.
- Options `--port`, `--domain` (HTTPS through one shared Caddy), `--email`,
  `--host` and `--accept-eula`. A busy default port moves to a free one, and
  the options of the last run are remembered.
- Debian, Ubuntu and the Red Hat family; Docker from Docker's official
  repository when it is missing.
- CI: ShellCheck and `bash -n` on every script, and a check that the built
  files match `src/`.

[1.0.0]: https://github.com/sexfrance/selfhosted-app-installer/releases/tag/v1.0.0
