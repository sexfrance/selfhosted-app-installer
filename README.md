<p align="center"><img src="assets/banner.png" alt="selfhosted-app-installer: One-command self-hosted app installer" width="100%"></p>

# selfhosted-app-installer

[![CI](https://github.com/sexfrance/selfhosted-app-installer/actions/workflows/ci.yml/badge.svg)](https://github.com/sexfrance/selfhosted-app-installer/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Debian | Ubuntu | RHEL family](https://img.shields.io/badge/runs%20on-Debian%20%7C%20Ubuntu%20%7C%20RHEL%20family-informational)](#supported-systems)

**velo-apps** is a free, open-source, one-command installer for popular
self-hosted apps on any Linux server. Install **WordPress, Nextcloud, n8n,
Uptime Kuma, Vaultwarden, Portainer, Coolify, Plausible Analytics, Nginx
Proxy Manager, a WireGuard VPN or a Minecraft server** with Docker, in a few
minutes, from a simple menu or a single command.

It is secure by default: every app gets its admin account **before** it can
be reached from the internet, and every password is generated on your
server and stays there.

velo-apps by VeloRDP - or get it pre-installed on a VeloRDP server in one click ([velordp.cloud](https://velordp.cloud)).

## Quick start

On your server, as root:

```bash
curl -sL https://velordp.cloud/apps.sh | bash
```

<p align="center"><img src="assets/demo.png" alt="selfhosted-app-installer example" width="90%"></p>

Not root? Put `sudo` in front of `bash`. A menu opens: pick an app, answer
one or two optional questions (a domain, your e-mail), and wait a few
minutes. At the end you see the address to open and your login, which is
also kept in `/root/velo-apps/<app>.txt`.

Prefer to read the script before you run it? Download it first, or clone
this repository:

```bash
curl -sLo velo-apps.sh https://velordp.cloud/apps.sh
less velo-apps.sh
sudo bash velo-apps.sh
```

```bash
git clone https://github.com/sexfrance/selfhosted-app-installer.git
cd selfhosted-app-installer
sudo bash velo-apps.sh
```

## The apps

| App | What it is | Recommended vCPU / RAM / disk | Ports | Domain + HTTPS | First login |
| --- | --- | --- | --- | --- | --- |
| `docker-portainer` | Docker with Portainer, a web page to run your containers | 1 / 1 GB / 10 GB | 9443 (HTTPS, self-signed) | no | `admin` + generated password |
| `wordpress` | Website and blog builder, with its own MariaDB | 1 / 2 GB / 10 GB | 80 | yes | `admin` + generated password |
| `nextcloud` | Your own cloud for files, calendars and contacts | 2 / 4 GB / 30 GB | 80 | yes | `admin` + generated password |
| `uptime-kuma` | Watches your sites and tells you when one goes down | 1 / 1 GB / 5 GB | 3001 | yes | `admin` + generated password |
| `n8n` | Workflow automation | 1 / 2 GB / 10 GB | 5678 | yes | your e-mail + generated password |
| `vaultwarden` | Password manager server for the Bitwarden apps | 1 / 1 GB / 5 GB | 8443 (HTTPS, self-signed) | yes | sign-ups closed; only your e-mail is invited |
| `minecraft` | Minecraft Java Edition server | 2 / 4 GB / 10 GB | 25565 | no | join with the server address |
| `wireguard` | Your own VPN, first device ready to import | 1 / 1 GB / 1 GB | 51820/udp | no | device config + QR code |
| `nginx-proxy-manager` | Point domains at your apps, with free HTTPS | 1 / 1 GB / 5 GB | 80, 443, 81 (admin) | no | your e-mail + generated password |
| `coolify` | Deploy apps, databases and sites from Git | 2 / 4 GB / 40 GB | 8000, 80, 443, 6001, 6002 | no | your e-mail + generated password |
| `plausible` | Simple, privacy-friendly website analytics (Community Edition) | 1 / 2 GB / 20 GB | 8000 | yes | your e-mail + generated password |

The recommended sizes are for each app on its own; apps on one server add
up. Below the recommendation an app still installs, and velo-apps says it
may be slow. Minecraft sizes itself to the server: the game gets 60% of the
memory for its Java heap (1 to 16 GB), about three quarters with Java's
overhead.

WireGuard and Coolify need a virtual machine or a dedicated server (not a
container). Nginx Proxy Manager and Coolify take ports 80 and 443 for
themselves, so they do not go on the same server as an app served on a
domain by velo-apps.

## Usage

```text
velo-apps.sh                          Open the menu and pick an app.
velo-apps.sh install <app> [options]  Install an app (run it again to repair it).
velo-apps.sh list                     The apps, with their recommended sizes.
velo-apps.sh status                   What is installed, and whether it runs.
velo-apps.sh uninstall <app> [--purge] [--yes]
```

Install options:

| Option | What it does |
| --- | --- |
| `--port N` | The port the app is reached on. Default: the app's own port. When another program already uses it, velo-apps picks a free one nearby (8080, 8088, ...) and says so. |
| `--domain NAME` | Serve the app on this domain over HTTPS with a free certificate (one shared Caddy on ports 80 and 443). Point the domain at the server first. Several apps can each have their own domain. |
| `--email ADDRESS` | Your e-mail: the login for apps that use one, the invited account for Vaultwarden, and the contact for the HTTPS certificate. |
| `--host ADDRESS` | The address written in your login file. Useful behind NAT, where the server does not know its public address. |
| `--accept-eula` | Minecraft only: you accept the [Minecraft EULA](https://aka.ms/MinecraftEULA). The menu asks instead. |

Examples, also straight from the web:

```bash
curl -sL https://velordp.cloud/apps.sh | bash -s -- install uptime-kuma
curl -sL https://velordp.cloud/apps.sh | bash -s -- install wordpress --domain blog.example.com --email you@example.com
curl -sL https://velordp.cloud/apps.sh | bash -s -- install minecraft --accept-eula
```

Every script in [`apps/`](apps) also runs on its own:
`sudo bash apps/nextcloud.sh --domain cloud.example.com`.

**Running it again is safe.** An install keeps the data, Docker volumes and
passwords of the earlier run, and remembers its options, so
`velo-apps.sh install <app>` with no options repairs the app the way it was
set up. For the Docker apps it also pulls newer images of the same tag (for
example `latest`), so it doubles as an update; Coolify updates itself from
its own dashboard.

**Uninstall** stops the app and removes its containers. Its data, passwords
and login stay, so `install` brings it back as it was. `--purge` deletes the
data too, after showing exactly what goes, and cannot be undone. Docker
itself and the other apps are never touched.

## Security design

- **The admin exists before the app is public.** Many apps let the first
  visitor create the admin account, and scanners find a new server within
  minutes. So each web app starts on `127.0.0.1` only, velo-apps creates the
  admin account itself (or checks that the app made it), and only then opens
  the port or serves the domain. If the account cannot be made, the install
  stops and the app stays private.

  | App | How the admin is made before it goes public |
  | --- | --- |
  | Portainer | `--admin-password-file`; public once `/api/users/admin/check` answers 204 |
  | WordPress | `wp core install` (WP-CLI); public once `wp core is-installed` says so |
  | Nextcloud | `NEXTCLOUD_ADMIN_USER/PASSWORD`; public once `occ status` says `installed: true` |
  | Uptime Kuma | its own `setup` call, sent from inside the container |
  | n8n | `POST /rest/owner/setup`, the call its setup page makes |
  | Vaultwarden | `SIGNUPS_ALLOWED=false`; only your e-mail is invited; the admin page needs a 48-character token |
  | Nginx Proxy Manager | `INITIAL_ADMIN_EMAIL/PASSWORD`; admin page public once `/api/` reports `"setup": true` |
  | Coolify | its documented `ROOT_USER_EMAIL/PASSWORD` install, which closes registration |
  | Plausible CE | the owner is created through the release's own `rpc`; registration is then invite-only |
  | Minecraft | only the game port is published; RCON stays inside Docker |
  | WireGuard | keys are generated on the server |

- **Passwords are generated on your server and never sent anywhere.** They
  come from `/dev/urandom`, live in `/opt/velo-apps/<app>/.secrets` (root
  only) and are written to `/root/velo-apps/<app>.txt` (mode 600); velo-apps
  does not write them to its install log. velo-apps has no account, no telemetry and
  no phone-home. It only downloads what an install needs: packages from your
  system's repositories and Docker's, the app images, Plausible CE from its
  GitHub repository, Coolify's own installer, and an HTTPS certificate from
  Let's Encrypt when you use `--domain`.
- **Nothing already on the server is removed.** Ports in use stop the
  install with a sentence naming the program (or move the app to a free
  port), an existing WireGuard setup is left alone, and Docker is installed
  only when it is missing.
- **Docker from Docker's official repository.** When Docker is missing it
  comes from `download.docker.com` (apt or dnf), as in Docker's own install
  guide. If that repository has no packages for your release yet, the
  system's own `docker.io` is used.
- **Docker and firewalls.** Docker publishes ports past ufw's rules. That is
  one more reason apps listen on `127.0.0.1` until they are ready. velo-apps
  opens the ports it uses in firewalld or ufw when they are on; a firewall in
  front of the server (your provider's) is yours to open.

Found a security problem? Please report it privately through GitHub
(Security tab, "Report a vulnerability") rather than in a public issue.

## Where things are

| Path | What |
| --- | --- |
| `/root/velo-apps/<app>.txt` | Your login and the app's address (root only) |
| `/opt/velo-apps/<app>/` | The app's compose file and `.secrets` |
| `/opt/velo-apps/caddy/` | The shared Caddy for apps on a domain |
| `/var/lib/velo-apps/<app>/` | Status, saved options and `install.log` |
| Docker Compose project `velo-<app>` | `docker compose -p velo-<app> ps` |

## Supported systems

Debian 12 and 13, Ubuntu 22.04, 24.04 and 26.04, and the Red Hat family:
RHEL, AlmaLinux, Rocky Linux, CentOS Stream and Fedora. On a new cloud
server velo-apps first waits for cloud-init to finish. Inside a container
(LXC), Docker needs the container's nesting and keyctl features.

This is the first public release. CI checks every script with ShellCheck
and `bash -n`; if an install does not work on your system, please open an
issue with the end of its log (`/var/lib/velo-apps/<app>/install.log`).

## Contributing

Each app is one small file in [`src/apps/`](src/apps); `tools/build.sh`
builds `velo-apps.sh` and `apps/`. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). The apps themselves keep their own licences.
