{
  lib,
  pkgs,
  stateDir,
  commands ? {
    gpg = lib.getExe' pkgs.gnupg "gpg";
    pass = lib.getExe' pkgs.pass "pass";
  },
}:
pkgs.writeShellScript "protonmail-bridge-init" ''
  set -euo pipefail
  umask 0077
  export GNUPGHOME=${lib.escapeShellArg "${stateDir}/.gnupg"}
  export PASSWORD_STORE_DIR=${lib.escapeShellArg "${stateDir}/.password-store"}
  ${pkgs.coreutils}/bin/mkdir -p "$GNUPGHOME"
  ${pkgs.coreutils}/bin/chmod 0700 "$GNUPGHOME"
  secret_fingerprint() {
    ${commands.gpg} --batch --list-secret-keys --with-colons "$@" | ${pkgs.gawk}/bin/awk -F: '/^fpr:/{ if (!found) print $10; found=1 }'
  }
  keyId="$(secret_fingerprint)"
  if [ -z "$keyId" ]; then
    if [ -d "$PASSWORD_STORE_DIR" ] && [ -n "$(${pkgs.findutils}/bin/find "$PASSWORD_STORE_DIR" -mindepth 1 -print -quit)" ]; then
      echo "Bridge keychain exists but its private key is unavailable; restore matching state instead of reinitializing" >&2
      exit 1
    fi
    ${commands.gpg} --batch --gen-key <<'KEY'
  %no-protection
  Key-Type: RSA
  Key-Length: 2048
  Name-Real: Proton Bridge
  %commit
  KEY
    keyId="$(secret_fingerprint)"
    test -n "$keyId"
  fi
  if [ ! -e "$PASSWORD_STORE_DIR/.gpg-id" ]; then
    if [ -d "$PASSWORD_STORE_DIR" ] && [ -n "$(${pkgs.findutils}/bin/find "$PASSWORD_STORE_DIR" -mindepth 1 -print -quit)" ]; then
      echo "Bridge keychain is nonempty but has no recipient marker; refusing to replace state" >&2
      exit 1
    fi
    ${commands.pass} init "$keyId"
  fi
  matchingRecipient=0
  while IFS= read -r recipient || [ -n "$recipient" ]; do
    # pass accepts inline comments and surrounding shell whitespace.
    read -r recipient <<< "''${recipient%%#*}"
    [ -n "$recipient" ] || continue
    if recipientKey="$(secret_fingerprint -- "$recipient" 2>/dev/null)" && [ -n "$recipientKey" ]; then
      matchingRecipient=1
      break
    fi
  done < "$PASSWORD_STORE_DIR/.gpg-id"
  if [ "$matchingRecipient" -ne 1 ]; then
    echo "Bridge keychain has no matching recipient private key; restore matching state" >&2
    exit 1
  fi
  ${pkgs.coreutils}/bin/chmod 0700 "$PASSWORD_STORE_DIR"
''
