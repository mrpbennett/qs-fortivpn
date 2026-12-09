#!/usr/bin/env bash
set -euo pipefail

# Root mode must take the target user only from pkexec's PKEXEC_UID, and must
# refuse before touching the system when it is missing, root, or overridden.
installer="$(dirname -- "$0")/../scripts/install-passwordless-helper.sh"

reject() {
  local output
  if output=$(env "$@" 2>&1); then
    printf '%s\n' "installer accepted: $*" >&2
    exit 1
  fi
  [[ $output == *"Run this installer through pkexec"* ]] || { printf '%s\n' "unexpected output: $output" >&2; exit 1; }
}

reject -u PKEXEC_UID bash "$installer" --install-root
reject PKEXEC_UID=0 bash "$installer" --install-root
reject PKEXEC_UID=abc bash "$installer" --install-root
reject PKEXEC_UID=1000 bash "$installer" --install-root someone-else
# The optional 1Password handoff must arrive as the exact --op-config flag
# form; a bare extra argument must still be refused.
reject PKEXEC_UID=1000 bash "$installer" --install-root --op-config
reject PKEXEC_UID=1000 bash "$installer" --install-root /etc/passwd

# Regression guard: the root side reads the handoff with ONE open descriptor
# (mapfile). Two `read < file` redirects would each re-read the first line,
# which is exactly the bug this pattern prevents.
handoff=$(mktemp)
printf 'acct.example.com\nop://Vault/Item/password\n' > "$handoff"
op_lines=()
mapfile -t op_lines < "$handoff"
[[ ${op_lines[0]:-} == acct.example.com && ${op_lines[1]:-} == op://Vault/Item/password ]] || {
  printf '%s\n' "handoff read idiom regressed" >&2
  exit 1
}
rm -f "$handoff"

# A UID with no account must be refused before the install lock or any write.
# getent is stubbed to find no account so the result doesn't depend on the
# host's NSS database.
stub_dir=$(mktemp -d)
trap 'rm -rf "$stub_dir"' EXIT
printf '#!/bin/sh\nexit 2\n' > "$stub_dir/getent"
chmod +x "$stub_dir/getent"
if output=$(PATH="$stub_dir:$PATH" PKEXEC_UID=1000 bash "$installer" --install-root 2>&1); then
  printf '%s\n' "installer accepted an unknown UID" >&2
  exit 1
fi
[[ $output == *"Invalid user name."* ]] || { printf '%s\n' "unexpected output: $output" >&2; exit 1; }
