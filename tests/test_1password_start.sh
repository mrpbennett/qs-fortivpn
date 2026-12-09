#!/usr/bin/env bash
# Test: with a complete 1password.conf, start fetches the password through
# the configured op binary, builds a RAM-only runtime config, passes it to
# openfortivpn, and keeps the password out of output and argv. The OTP, when
# given, goes into the runtime config too — never into argv.
#
# Stubs sudo, systemd-run, systemctl, timeout, and openfortivpn on PATH so
# the helper never touches the real system or 1Password.
#
# Run: sudo bash tests/test_1password_start.sh
set -euo pipefail

[[ $(id -u) == 0 ]] || { echo "This test must be run as root (sudo)." >&2; exit 1; }

DIR="$(cd "$(dirname "$0")/.." && pwd)"
HELPER="$DIR/scripts/omarchy-fortivpn-helper"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# ---- stubs ----
BIN="$WORK/bin"
mkdir -p "$BIN"

printf '#!/bin/bash\necho "OPENFORTIVPN_ARGS=$*"\nexit 0\n' > "$BIN/openfortivpn"
printf '#!/bin/bash\nwhile [[ $# -gt 0 ]]; do case "$1" in */openfortivpn|openfortivpn) exec "$@";; *) shift;; esac; done; exit 1\n' > "$BIN/systemd-run"
printf '#!/bin/bash\ncase "${2:-}" in reset-failed|stop) exit 0;; is-active) echo inactive; exit 3;; esac; exit 0\n' > "$BIN/systemctl"
printf '#!/bin/bash\nexit 1\n' > "$BIN/timeout"
# sudo stub: drop "-u <user>" and exec the rest (env ... op read ...)
printf '#!/bin/bash\nwhile [[ $# -gt 0 ]]; do case "$1" in -u) shift 2;; *) break;; esac; done; exec "$@"\n' > "$BIN/sudo"
# op stub: emit a fake password for any invocation
printf '#!/bin/bash\necho "fakepw-from-op"\n' > "$BIN/op"
chmod +x "$BIN"/*

# ---- root-owned config dir: gateway settings, NO stored password ----
CDIR="$WORK/conf"
mkdir -p "$CDIR"; chmod 700 "$CDIR"; chown root:root "$CDIR"
CFILE="$CDIR/omarchy.conf"
printf 'host = 192.0.2.1\nport = 4443\nusername = testuser\n  password = ***' > "$CFILE"
chmod 600 "$CFILE"; chown root:root "$CFILE"

# ---- fake 1Password source pointing at the stubs ----
OPFILE="$WORK/op.conf"
{
  printf "OP_ACCOUNT='test.1password.com'\n"
  printf "OP_REF='op://Test/Item/password'\n"
  printf "OP_USER='root'\n"
  printf "OP_BIN='%s'\n" "$BIN/op"
} > "$OPFILE"
chmod 600 "$OPFILE"; chown root:root "$OPFILE"

# ---- patched helper: every path points into the sandbox ----
PATCHED="$WORK/helper.sh"
sed "s|^CONF=.*|CONF=$CFILE|;s|^CONF_DIR=.*|CONF_DIR=$CDIR|;s|^OP_CONFIG=.*|OP_CONFIG=$OPFILE|;s|^RUN_DIR=.*|RUN_DIR=$WORK/run|;s|^RUN_CONF=.*|RUN_CONF=$WORK/run/omarchy.conf|;s|^LOCK=.*|LOCK=$WORK/lock|;s|^PATH=.*|PATH=$BIN:/usr/sbin:/usr/bin:/sbin:/bin|" "$HELPER" > "$PATCHED"
chmod +x "$PATCHED"

t_pass=0
t_fail=0
ok()  { echo "  ok  $1"; t_pass=$((t_pass+1)); }
bad() { echo " FAIL $1"; t_fail=$((t_fail+1)); }

out=$("$PATCHED" start 2>&1) || true

if grep -qF "OPENFORTIVPN_ARGS=192.0.2.1:4443 -c $WORK/run/omarchy.conf" <<<"$out"; then
  ok "runtime config reaches openfortivpn"
else
  bad "runtime config reaches openfortivpn ($out)"
fi
if [[ -f "$WORK/run/omarchy.conf" ]]; then
  ok "runtime config created"
else
  bad "runtime config created"
fi
if grep -q '^password = fakepw-from-op$' "$WORK/run/omarchy.conf" 2>/dev/null; then
  ok "fetched password lands in the runtime config"
else
  bad "fetched password lands in the runtime config"
fi
if grep -qE '^(host|username) = ' "$WORK/run/omarchy.conf" 2>/dev/null; then
  ok "gateway settings copied into the runtime config"
else
  bad "gateway settings copied into the runtime config"
fi
if grep -q 'storedcopy' "$WORK/run/omarchy.conf" 2>/dev/null; then
  bad "indented stored password must be stripped from the runtime config"
else
  ok "indented stored password stripped from the runtime config"
fi
if [[ $(grep -c '^password = ' "$WORK/run/omarchy.conf" 2>/dev/null || true) == 1 ]]; then
  ok "exactly one password line in the runtime config"
else
  bad "exactly one password line in the runtime config"
fi
if grep -q 'fakepw' <<<"$out"; then
  bad "password must not appear in output or argv"
else
  ok "password stays out of output and argv"
fi
if ! grep -q '^password' "$CFILE"; then
  ok "stored config untouched (no password written)"
else
  bad "stored config untouched (no password written)"
fi

out2=$("$PATCHED" start 654321 2>&1) || true
if grep -q '^otp = 654321$' "$WORK/run/omarchy.conf"; then
  ok "OTP (argument form) lands in the runtime config"
else
  bad "OTP (argument form) lands in the runtime config"
fi
if grep -q -- '--otp' <<<"$out2"; then
  bad "OTP must not appear in argv"
else
  ok "OTP stays out of argv"
fi
if grep -qF "OPENFORTIVPN_ARGS=192.0.2.1:4443 -c $WORK/run/omarchy.conf" <<<"$out2"; then
  ok "second start reuses the runtime config path"
else
  bad "second start reuses the runtime config path"
fi

out3=$(printf '246810\n' | "$PATCHED" start 2>&1) || true
if grep -q '^otp = 246810$' "$WORK/run/omarchy.conf"; then
  ok "OTP via stdin lands in the runtime config"
else
  bad "OTP via stdin lands in the runtime config"
fi
if grep -q -- '--otp' <<<"$out3"; then
  bad "stdin OTP must not appear in argv"
else
  ok "stdin OTP stays out of argv"
fi

echo ""
echo "$t_pass passed, $t_fail failed"
exit "$t_fail"
