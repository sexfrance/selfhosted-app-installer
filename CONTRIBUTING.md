# Contributing

Thank you for helping. Bug reports, fixes and new apps are all welcome.

## Reporting a problem

Open an issue with:

- the system (`cat /etc/os-release`) and whether it is a VM, a dedicated
  server or a container;
- the command you ran;
- the end of the install log: `tail -n 50 /var/lib/velo-apps/<app>/install.log`.

velo-apps does not write passwords to the log, but read it before you paste
it, for anything else you would rather not share (addresses, domains).

Security problems: please report them privately through GitHub (Security
tab, "Report a vulnerability"), not in a public issue.

## How the repository is laid out

```text
src/common.sh        shared helpers: options, ports, Docker, secrets, going public
src/apps/<app>.sh    one file per app: install_<app> (and uninstall_<app> when needed)
src/cli.sh           velo-apps.sh's menu and commands (install, list, status, uninstall)
src/standalone.sh    the entry point of a single-app script
tools/build.sh       builds velo-apps.sh and apps/<app>.sh from src/
velo-apps.sh         built: every app in one file (what velordp.cloud/apps.sh serves)
apps/<app>.sh        built: one app per file, each runs on its own
```

Edit the files in `src/`, then run `bash tools/build.sh`. Never edit
`velo-apps.sh` or `apps/` by hand: the next build overwrites them, and CI
fails when they are not up to date.

## Rules every app keeps

1. **Safe to run again.** Every step checks what is already there and keeps
   the data, volumes and passwords of an earlier run. Use `secret` or
   `strong_secret` for every password, so it is the same on every run.
2. **No open setup page, ever.** A web app publishes its port on
   `127.0.0.1` only (`"127.0.0.1:$port:..."` in its compose file) until the
   script has made its admin account, and checks that it exists. Only then
   `go_public` (or `use_domain`). If the account cannot be made, `fail` and
   leave the app private.
3. **Passwords stay on the server.** Generate them on the server, write
   them only to the login file (`write_info`) and `.secrets`, never to the
   log or the terminal output of a command.
4. **Never remove what was already there.** Check ports with `choose_port`
   and `need_port`; leave anything velo-apps did not create alone.
5. **Say what happened and what to do.** Every `fail` message is one or two
   plain sentences the reader can act on, and ends with what to do next.
6. **Debian, Ubuntu and the Red Hat family.** Use `pkg_install`,
   `need_cmd` and `ensure_docker`, never `apt-get` or `dnf` directly, unless
   a package name differs between the families.

Write in plain, clear English: messages, comments and docs.

## Adding an app

1. Add its line to `app_meta` and its id to `VELO_APP_IDS` in
   `src/common.sh` (name, summary, recommended vCPU, RAM and disk with the
   source of those figures in your pull request, typical minutes, ports,
   traits).
2. Create `src/apps/<app>.sh` with `# shellcheck shell=bash` on its first
   line and an `install_<app>` function (dashes become underscores). Start
   from an existing app that works the same way. Add `uninstall_<app>` only
   when removing the compose project is not enough.
3. Run `bash tools/build.sh`, then the checks below.
4. Add the app to the table in `README.md` and a line to `CHANGELOG.md`.

## Checks

Before a pull request:

```bash
bash tools/build.sh --check
find . -name '*.sh' -not -path './.git/*' -exec bash -n {} \;
shellcheck $(find . -name '*.sh' -not -path './.git/*')
```

CI runs the same on every push and pull request.

Then install the app for real on a fresh, throwaway server: Ubuntu 24.04,
Debian 12 and Rocky Linux 9 if you can. Check that:

- while it installs, `ss -ltn` shows the app's port on `127.0.0.1` only;
- once installed, the page asks you to sign in (never to create an admin),
  and the login in `/root/velo-apps/<app>.txt` works;
- running the same install again ends "ready" and keeps the same login;
- `velo-apps.sh uninstall <app>` keeps the data, a new `install` brings it
  back, and `uninstall <app> --purge` removes it.

## Pull requests

Keep them small and about one thing. Say what you changed, why, and how you
tested it. By contributing you agree that your work is released under the
MIT licence of this project.
