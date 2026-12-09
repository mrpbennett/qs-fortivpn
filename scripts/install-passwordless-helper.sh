#!/usr/bin/env bash
# Installs the root-owned helper and a sudo rule limited to that helper.
set -euo pipefail

HELPER=/usr/local/libexec/omarchy-fortivpn-helper
CLI=/usr/local/bin/omarchy-fortivpn
SUDOERS=/etc/sudoers.d/omarchy-fortivpn

if [[ ${1:-} == --install-root ]]; then
  # pkexec sets PKEXEC_UID to the authenticated caller; it cannot be forged.
  # The optional 1Password handoff arrives as the exact --op-config <file> form.
  [[ $# == 1 || ($# == 3 && $2 == --op-config) ]] || { printf '%s\n' "Run this installer through pkexec as your desktop user." >&2; exit 1; }
  [[ ${PKEXEC_UID:-} =~ ^[1-9][0-9]*$ ]] || { printf '%s\n' "Run this installer through pkexec as your desktop user." >&2; exit 1; }
  # getent resolves an all-digit key strictly as a UID, never as a user name.
  user=$(getent passwd "$PKEXEC_UID" | cut -d: -f1) || user=""
  [[ $user =~ ^[a-z_][a-z0-9_-]*\$?$ ]] || { printf '%s\n' "Invalid user name." >&2; exit 1; }
  # Optional 1Password handoff: the user side collected OP_ACCOUNT and OP_REF
  # (environment or prompt) into a 0600 file, because pkexec sanitizes the
  # environment. It holds no secret value — only the account address and the
  # item reference. The root side never deletes caller-supplied paths; the
  # user side cleans up its own temp file after pkexec returns.
  op_account="" op_ref=""
  if [[ $# == 3 ]]; then
    op_handoff=$3
    [[ -f $op_handoff && ! -L $op_handoff ]] || { printf '%s\n' "Missing 1Password handoff file." >&2; exit 1; }
    [[ $(stat -c %u -- "$op_handoff") == "$PKEXEC_UID" ]] || { printf '%s\n' "1Password handoff file is not owned by the invoking user." >&2; exit 1; }
    # Both lines from ONE open descriptor: mapfile reads them sequentially,
    # where two `read < file` redirects would each re-read the first line.
    op_lines=()
    mapfile -t op_lines < "$op_handoff"
    op_account=${op_lines[0]:-}
    op_ref=${op_lines[1]:-}
    [[ -n $op_account && -n $op_ref ]] || { printf '%s\n' "1Password handoff is incomplete." >&2; exit 1; }
    [[ $op_account =~ ^[A-Za-z0-9.-]+$ ]] || { printf '%s\n' "Invalid 1Password account." >&2; exit 1; }
    [[ $op_ref == op://?* && $op_ref != *"'"* ]] || { printf '%s\n' "Invalid secret reference; expected op://Vault/Item/field." >&2; exit 1; }
  fi
  # Serialize installs system-wide: overlapping runs would back up each
  # other's files and a failed run could roll back a successful one.
  exec 9> /run/omarchy-fortivpn-install.lock
  flock -n 9 || { printf '%s\n' "Another FortiVPN setup is already running." >&2; exit 1; }
  script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
  install -d -o root -g root -m 755 "${HELPER%/*}" "${CLI%/*}" "${SUDOERS%/*}"
  bash -n "$script_dir/omarchy-fortivpn-helper"
  bash -n "$script_dir/omarchy-fortivpn"
  "$script_dir/omarchy-fortivpn-helper" status >/dev/null

  helper_tmp=$(mktemp "$HELPER.XXXXXX")
  cli_tmp=$(mktemp "$CLI.XXXXXX")
  sudoers_tmp=$(mktemp "$SUDOERS.tmp.XXXXXX")
  helper_backup=""
  cli_backup=""
  sudoers_backup=""
  had_helper=false
  had_cli=false
  had_sudoers=false
  committed=false
  op_tmp=""
  rollback() {
    if [[ $committed != true ]]; then
      if [[ $had_helper == true ]]; then mv -f "$helper_backup" "$HELPER" || true; else rm -f "$HELPER"; fi
      if [[ $had_cli == true ]]; then mv -f "$cli_backup" "$CLI" || true; else rm -f "$CLI"; fi
      if [[ $had_sudoers == true ]]; then mv -f "$sudoers_backup" "$SUDOERS" || true; else rm -f "$SUDOERS"; fi
    fi
    rm -f "$helper_tmp" "$cli_tmp" "$sudoers_tmp" "$helper_backup" "$cli_backup" "$sudoers_backup" "$op_tmp"
  }
  trap rollback EXIT
  if [[ -e $HELPER ]]; then helper_backup=$(mktemp "$HELPER.backup.XXXXXX"); cp -a -- "$HELPER" "$helper_backup"; had_helper=true; fi
  if [[ -e $CLI ]]; then cli_backup=$(mktemp "$CLI.backup.XXXXXX"); cp -a -- "$CLI" "$cli_backup"; had_cli=true; fi
  if [[ -e $SUDOERS ]]; then sudoers_backup=$(mktemp "$SUDOERS.backup.XXXXXX"); cp -a -- "$SUDOERS" "$sudoers_backup"; had_sudoers=true; fi
  install -o root -g root -m 755 "$script_dir/omarchy-fortivpn-helper" "$helper_tmp"
  install -o root -g root -m 755 "$script_dir/omarchy-fortivpn" "$cli_tmp"
  "$helper_tmp" status >/dev/null
  printf '%s ALL=(root) NOPASSWD: %s reset, %s journal *, %s status, %s stop, %s start, %s start *\n' \
    "$user" "$HELPER" "$HELPER" "$HELPER" "$HELPER" "$HELPER" "$HELPER" > "$sudoers_tmp"
  chown root:root "$sudoers_tmp"
  chmod 440 "$sudoers_tmp"
  visudo -cf "$sudoers_tmp"
  mv -f "$helper_tmp" "$HELPER"
  mv -f "$cli_tmp" "$CLI"
  mv -f "$sudoers_tmp" "$SUDOERS"
  "$HELPER" status >/dev/null
  committed=true

  # Optional 1Password source. An existing configuration is always kept —
  # switching sources is a deliberate act, not a side effect of updating.
  OP_CONFIG=/etc/openfortivpn/1password.conf
  if [[ -n $op_account && -n $op_ref ]]; then
    if [[ -e $OP_CONFIG ]]; then
      printf '%s\n' "Keeping the existing 1Password source in $OP_CONFIG."
    else
      install -d -o root -g root -m 700 /etc/openfortivpn
      # Stage the config in the same directory and rename, so an interrupted
      # or failed write can never leave a partial 1password.conf behind.
      op_tmp=$(mktemp "$OP_CONFIG.tmp.XXXXXX")
      {
        printf '%s\n' "# Managed by install-passwordless-helper.sh; read by the FortiVPN controller."
        printf 'OP_ACCOUNT=%s\n' "'$op_account'"
        printf 'OP_REF=%s\n' "'$op_ref'"
        printf 'OP_USER=%s\n' "'$user'"
      } > "$op_tmp"
      chown root:root "$op_tmp"
      chmod 600 "$op_tmp"
      mv -f "$op_tmp" "$OP_CONFIG"
      op_tmp=""
      printf '%s\n' "Configured the 1Password password source in $OP_CONFIG."
      # Enabling the source fulfils the "never on disk" promise: drop any
      # saved copy now, while the switch is deliberate. To revert, remove
      # this file and save a password again in the panel.
      if [[ -f /etc/openfortivpn/omarchy.conf ]] && grep -qE '^[[:space:]]*password[[:space:]]*=' /etc/openfortivpn/omarchy.conf; then
        sed -i '/^[[:space:]]*password[[:space:]]*=/d' /etc/openfortivpn/omarchy.conf
        chown root:root /etc/openfortivpn/omarchy.conf
        chmod 600 /etc/openfortivpn/omarchy.conf
        printf '%s\n' "Removed the saved password from /etc/openfortivpn/omarchy.conf; the 1Password source replaces it."
      fi
    fi
  elif [[ ! -e $OP_CONFIG ]]; then
    printf '%s\n' "Password source: the password saved in /etc/openfortivpn/omarchy.conf. Re-run with OP_ACCOUNT and OP_REF set (or answer the prompt) to switch to 1Password."
  fi
  printf '%s\n' "Installed and verified FortiVPN controller for $user."
  exit 0
fi

[[ $EUID != 0 ]] || { printf '%s\n' "Run this installer as your normal desktop user." >&2; exit 1; }
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

# Optional 1Password source. Set OP_ACCOUNT and OP_REF (both or neither) in
# the environment for a scripted install; when interactive and unset, ask
# once. Skipping keeps the saved-password mode. pkexec sanitizes the
# environment, so the values travel to the root side through a 0600 handoff
# file instead of the environment or argv.
op_account="${OP_ACCOUNT:-}"
op_ref="${OP_REF:-}"
if [[ -n $op_account || -n $op_ref ]] && [[ -z $op_account || -z $op_ref ]]; then
  printf '%s\n' "Set both OP_ACCOUNT and OP_REF, or neither." >&2
  exit 1
fi
if [[ -z $op_account && -z $op_ref && -t 0 && -t 1 ]]; then
  printf '%s\n' "Optional: source the VPN password from 1Password at connect time instead"
  printf '%s\n' "of storing it in /etc/openfortivpn/omarchy.conf. Press Enter to skip."
  IFS= read -r -p "1Password account (e.g. you.1password.com): " op_account || op_account=""
  if [[ -n $op_account ]]; then
    IFS= read -r -p "Secret reference (op://Vault/Item/field): " op_ref || op_ref=""
    if [[ -z $op_ref ]]; then
      printf '%s\n' "A secret reference is required with an account; skipping 1Password." >&2
    fi
  fi
fi
op_args=()
op_handoff=""
if [[ -n $op_account && -n $op_ref ]]; then
  op_handoff=$(mktemp "${TMPDIR:-/tmp}/omarchy-fortivpn-op.XXXXXX")
  chmod 600 "$op_handoff"
  printf '%s\n%s\n' "$op_account" "$op_ref" > "$op_handoff"
  op_args=(--op-config "$op_handoff")
fi
rc=0
pkexec /usr/bin/bash "$script_dir/install-passwordless-helper.sh" --install-root "${op_args[@]}" || rc=$?
[[ -z $op_handoff ]] || rm -f "$op_handoff"
exit "$rc"
