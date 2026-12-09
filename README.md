# FortiVPN Omarchy Widget

![preview](preview.png)

A native [Omarchy](https://omarchy.org/) bar widget for connecting to a
Fortinet SSL-VPN gateway (FortiToken 2FA) via
[openfortivpn](https://github.com/adrienverge/openfortivpn), the open-source
FortiClient-compatible VPN client.

## Features

- Bar icon shows disconnected / connecting / connected / failed at a glance
- Click opens a panel to enter the gateway host, port, username, password,
  and (per-connection) FortiToken code
- Right click on the bar icon toggles connect/disconnect without opening
  the panel
- Trust-on-first-use certificate pinning, with an explicit confirmation
  dialog showing the SHA-256 fingerprint — never auto-trusted
- FortiToken push approval is supported too: just leave the code field blank
- Optional **1Password password source**: the password is fetched at connect
  time via `op read` (the 1Password app asks you to authenticate) and kept
  only in a RAM-only runtime config — never written to disk
- Multi-gateway auto-failover: specify multiple comma-separated gateways
  (up to 5); the helper probes TCP reachability and connects to the first
  responding host. **All gateways in a failover group must present the same
  TLS certificate** — the single trusted-cert pin is validated against
  whichever gateway is selected
- Support for optional VPN realm (e.g. `vendor` or `https://gateway:4443/vendor`);
  accepted characters: letters, digits, hyphens, underscores, and dots
- Also comes with a handy `omarchy-fortivpn` cli incase you ever need to connect via ssh

## Requirements

- `openfortivpn` on `PATH` — `sudo pacman -S openfortivpn` (Arch `extra`)
- A polkit authentication agent running (Omarchy ships one) — changing
  saved connection settings triggers the standard graphical auth prompt
- Optional, for the 1Password password source: `1password-cli` (`op`) on
  `PATH` and the 1Password desktop app with *Settings → Developer →
  Integrate with 1Password CLI* and *Settings → Security → Unlock using
  system authentication* both enabled

## How credentials are stored

This was the interesting part of building this thing, so it's worth
spelling out:

- **Host, port, username, realm** are non-secret and live in this widget's normal
  Omarchy `shell.json` entry, same as any other widget's settings.
- **Password** is never stored in `shell.json` or passed on any command line.
  It remains in transient QML/process memory only until it is handed to the
  privileged helper, then is cleared. It's written straight
  into **`/etc/openfortivpn/omarchy.conf`** — a config file owned by
   `root:root`, mode `600` — over the helper's stdin, so it never shows up in
   `ps`. After handoff, the widget persists only a boolean ("a password is
   saved"), never the value.

  When the optional **1Password password source** is configured (see
  below), this file holds no password at all: the controller fetches it
  at connect time, as the desktop user, and keeps it only in a RAM-only
  runtime config under `/run/omarchy-fortivpn/` (tmpfs, `root:root`,
  mode `600`, removed when you disconnect). The widget shows which source
  is active, taken from the controller's non-secret `status` report.
- **The FortiToken code (OTP)** is never written to disk anywhere. It's a
  30–60s TOTP, so persisting it would be pointless — you type it fresh each
  time you connect (or leave it blank for a push-approval token), and it's
  passed once to `openfortivpn --otp=` for that single connection attempt.
  It *is* visible in that process's argv for the life of the VPN session
  (`ps`/`/proc`), same as every other openfortivpn wrapper script in the
  wild — there's no other way to hand it a fresh one-time code
  non-interactively. On a shared multi-user box that's worth knowing; on a
  personal desktop it's a non-issue. (With the 1Password source active,
  the OTP travels on stdin and lands in the same RAM-only runtime config,
  so it stays out of the process list entirely.)
- **The gateway certificate fingerprint**, once trusted, is stored in both
  `shell.json` (so the widget can tell "still the same cert" from "cert
  changed" without needing root to read the config file) and in the config
  file itself as `trusted-cert = <sha256>`. It's not a secret — it's a
  public fact about the server — so there's no harm in it living in both
  places. **Note:** when using multi-gateway failover, a single certificate
  pin is stored and validated against whichever gateway is selected, so all
  gateways in the list must present the same TLS certificate.

Every write to the root-owned config file patches exactly one field (host+
port+username together, or password alone, or trusted-cert alone) via a
root-owned helper that reads the value from stdin and rewrites the file
atomically, so an edit to one field can never clobber another.

## 1Password password source (optional)

By default the password is saved in the root-owned gateway config, as
described above. As an alternative, the controller can fetch it from
**1Password** at connect time — the password then never exists on disk:

- The controller runs `op read --account <OP_ACCOUNT> "<OP_REF>"` **as the
  desktop user**, so the 1Password app's system-auth prompt appears (when
  the app is locked or its CLI session expired; with an unlocked app and a
  fresh session the fetch is silent).
- The fetched password — and the OTP, when you enter one — go into a
  RAM-only runtime config under `/run/omarchy-fortivpn/` (tmpfs,
  `root:root`, mode `600`), which `openfortivpn` reads. The config is
  removed whenever the unit exits — disconnect, failure, or drop — via
  `ExecStopPost`, and again on an explicit disconnect. Nothing is
  persisted and nothing appears in `ps`.
- A configured 1Password source takes precedence over a saved password.
  Enabling the source removes any saved copy from the gateway config
  (a one-time, deliberate migration); to revert, remove
  `1password.conf` and save a password again in the panel.
- The source is pinned by `/etc/openfortivpn/1password.conf` (root-owned,
  mode `600`, non-secret pointers only):

  | Variable | Meaning | Example |
  |---|---|---|
  | `OP_ACCOUNT` | 1Password account to use — required to disambiguate when the desktop app holds several accounts | `you.1password.com` |
  | `OP_REF` | Secret reference for the password field | `op://Personal/Fortigate VPN/password` |
  | `OP_USER` | Desktop user the fetch runs as (written by the installer) | `you` |
  | `OP_BIN` | Optional `op` binary override | `/usr/bin/op` |

  Find the reference in the 1Password app (⋮ next to the field → *Copy
  Secret Reference*) or with
  `op item get "<item>" --vault "<vault>" --format json --fields <field> | jq -r .reference`.
  A vault can live in any account the desktop app holds — check with
  `op vault list --account <account>`; the reference must name the account
  that holds the vault.
- With multi-gateway failover, one reference covers the whole group (all
  gateways share one credential).

**Configuring it** — run the installer with the two values in the
environment, or let it ask once when interactive:

```sh
OP_ACCOUNT=you.1password.com \
OP_REF='op://Personal/Fortigate VPN/password' \
./scripts/install-passwordless-helper.sh
```

The panel's **Set up / Update FortiVPN** button runs the installer too,
but without a terminal it never prompts — configure the source from a
terminal instead. An existing `/etc/openfortivpn/1password.conf` is always
kept on re-runs, so updating the plugin never switches sources
underneath you; to go back to the saved-password mode, remove that file.
Over SSH the auth prompt still appears on the desktop session, so approve
it there (or connect with an already-unlocked app and a fresh CLI
session).

## Why systemd instead of a raw process

Connecting spawns `openfortivpn` as a **transient systemd unit**
(`systemd-run --system --unit=omarchy-fortivpn ...`) rather than a
plain backgrounded process:

- `systemctl is-active omarchy-fortivpn.service` gives the widget a cheap,
  no-privilege way to poll connection state — no pidfile bookkeeping.
- The unit runs with `Type=notify`; openfortivpn signals systemd once the
  tunnel is actually up, so "connected" in the UI means the tunnel is
  really established, not just that a process launched.
- `systemctl stop` tears the tunnel down cleanly (openfortivpn handles
  `SIGTERM` to unwind pppd/routes/DNS).
- The installed helper reads recent logs for only
  `omarchy-fortivpn.service`, which is how the widget notices "gateway
  certificate not yet trusted" and shows the trust prompt instead of a
  generic error. This works without granting the desktop user access to all
  system journal entries.

## Passwordless Privilege Model

The first time you open the panel, click **Set up FortiVPN**. When a plugin
update ships a newer helper, the panel offers **Update FortiVPN** instead.
Without a desktop session (e.g. over SSH), run the same installer directly:

```sh
./scripts/install-passwordless-helper.sh
```

Either way it prompts once through polkit to install a root-owned helper at
`/usr/local/libexec/omarchy-fortivpn-helper` and a mode-`440` sudoers rule.
That rule permits only the helper's status, start, stop, reset, and constrained
journal actions to run without a password. Status reports non-secret readiness
and compatibility information. The journal action accepts only an attempt
timestamp and always reads a fixed number of entries from this VPN's unit.
Configuration changes are deliberately excluded and use polkit authentication,
preventing an arbitrary desktop process from silently redirecting the root VPN
endpoint. Runtime actions use `sudo -n`, so a missing or invalid installation
fails visibly instead of opening an authentication prompt. The helper cannot
execute arbitrary commands, read other units' logs, or manage other units.

The installer stages and validates the helper, CLI, and sudoers policy before
publishing them, then verifies the installed controller. It preserves the
previous installation if publishing fails.

This is intentionally narrower than granting passwordless `systemctl` access
or broad polkit permission to manage system units.

## Command line

The widget UI is the source of truth for the saved gateway and certificate
trust, and the controller for the password source (saved or 1Password).
Once those are configured, the installed `omarchy-fortivpn` command can
manage only the VPN lifecycle, including from an SSH session:

```sh
omarchy-fortivpn start          # prompts for a FortiToken code; blank uses push approval
omarchy-fortivpn start --push   # request push approval without a prompt
omarchy-fortivpn stop
omarchy-fortivpn status         # non-secret readiness diagnostics
```

The panel's setup/update button installs or updates this command too. A full-tunnel VPN may interrupt the
SSH session that started it when its routes take effect; the systemd service
continues running and can be stopped in a later session.

## Installing

```sh
mkdir -p ~/.config/omarchy/plugins
ln -s "$(pwd)" ~/.config/omarchy/plugins/mrpbennett.fortivpn
omarchy plugin enable mrpbennett.fortivpn
omarchy bar move mrpbennett.fortivpn --section right   # optional
```

Then open the panel and click **Set up FortiVPN**.

Omarchy runs the shell with Quickshell's file watching disabled, so code
changes under the symlinked plugin directory load only after
`omarchy-restart-shell` (`omarchy-shell shell rescanPlugins` is not enough).

## First connection

1. Open the panel, fill in **Gateway host** (single host or comma-separated list for failover), **port** (default 443), **Username**, and optional **Realm**, and click the save icon next to them.
2. Enter a **Password** and click its save icon — or skip this step when a
   1Password source is configured: connecting then fetches the password,
   and the 1Password app asks you to authenticate if it needs to.
3. Enter your FortiToken code (or leave it blank for push approval) and
   flip the switch / click Connect.
4. If the gateway's certificate hasn't been seen before, you'll get a
   dialog with its SHA-256 fingerprint. Only click **Trust** if it matches
   what your VPN administrator gave you — then connect again with a fresh
   code.

## Uninstalling

```sh
omarchy plugin disable mrpbennett.fortivpn   # or remove it from shell.json's plugins list
rm ~/.config/omarchy/plugins/mrpbennett.fortivpn   # the symlink
pkexec rm -f /etc/openfortivpn/omarchy.conf /etc/openfortivpn/1password.conf
pkexec rm -f /usr/local/libexec/omarchy-fortivpn-helper /usr/local/bin/omarchy-fortivpn /etc/sudoers.d/omarchy-fortivpn
```
