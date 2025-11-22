#!/usr/bin/env bash
set -euo pipefail

# --- Config ---
NETPLAN_FILE="/etc/netplan/00-installer-config.yaml"
OLD_HOST="ubuntu-template"

require_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "Please run as root: sudo $0"
    exit 1
  fi
}

backup_file() {
  local f="$1"
  local ts="$2"
  [[ -f "$f" ]] && cp -a "$f" "${f}.bak-${ts}"
}

validate_octet() {
  local x="$1"
  [[ "$x" =~ ^([0-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])$ ]]
}

# RFC 1123-ish hostname: allow short or FQDN; labels 1–63 chars, a–z0–9–
validate_hostname() {
  local h="$1"
  # Lowercase for safety
  if [[ "$h" != "${h,,}" ]]; then return 1; fi
  # No leading/trailing dot or hyphen overall
  if [[ "$h" =~ ^[\.-]|[\.-]$ ]]; then return 1; fi
  # Each label: start/end alnum; only hyphen in middle; 1–63 length
  IFS='.' read -r -a labels <<< "$h"
  if (( ${#labels[@]} == 0 )); then return 1; fi
  for lbl in "${labels[@]}"; do
    if [[ ! "$lbl" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
      return 1
    fi
  done
  return 0
}

# ---- Main ----
require_root

if [[ ! -f "$NETPLAN_FILE" ]]; then
  echo "Netplan file not found: $NETPLAN_FILE"
  exit 1
fi

echo "This will:"
echo "  - Update $NETPLAN_FILE address '- 192.168.3.X/24' to a new last octet"
echo "  - Change hostname from '$OLD_HOST' to your input"
echo "  - Update /etc/hostname and /etc/hosts"
echo

read -rp "Enter last octet for 192.168.3.<octet> (0-255): " OCTET
if ! validate_octet "$OCTET"; then
  echo "Invalid octet. Must be 0–255."
  exit 2
fi

read -rp "Enter new hostname (lowercase; short or FQDN, e.g. 'web01' or 'web01.example'): " NEW_HOST
NEW_HOST="${NEW_HOST,,}"
if ! validate_hostname "$NEW_HOST"; then
  echo "Invalid hostname. Use lowercase letters, digits, and hyphens; labels 1–63 chars."
  exit 3
fi

# Derive short host (first label) for /etc/hosts alias if FQDN supplied
SHORT_HOST="${NEW_HOST%%.*}"

echo
echo "Planned changes:"
echo "  - IP: 192.168.3.<X>/24  ->  192.168.3.${OCTET}/24"
echo "  - Hostname: ${OLD_HOST} -> ${NEW_HOST}"
read -rp "Proceed? [y/N]: " CONFIRM
[[ "${CONFIRM,,}" == "y" || "${CONFIRM,,}" == "yes" ]] || { echo "Aborted."; exit 0; }

TS="$(date +%Y%m%d-%H%M%S)"

# Backups
backup_file "$NETPLAN_FILE" "$TS"
backup_file "/etc/hosts" "$TS"
backup_file "/etc/hostname" "$TS"

# Update netplan: only first exact-match line "- 192.168.3.X/24"
# Preserve indentation and list dash spacing.
sed -E -i \
  "0,/^([[:space:]]*-[[:space:]]*)192\.168\.3\.[0-9]{1,3}(\/24)([[:space:]]*)$/s//\1192.168.3.${OCTET}\2\3/" \
  "$NETPLAN_FILE"

# Verify netplan update occurred
if ! grep -Eq "^[[:space:]]*-[[:space:]]*192\.168\.3\.${OCTET}/24([[:space:]]*)$" "$NETPLAN_FILE"; then
  echo "ERROR: Did not find or update the address line in $NETPLAN_FILE."
  echo "Restoring from backup..."
  cp -a "${NETPLAN_FILE}.bak-${TS}" "$NETPLAN_FILE"
  exit 4
fi

# Apply new hostname (/etc/hostname + runtime)
echo "$NEW_HOST" > /etc/hostname
hostnamectl set-hostname "$NEW_HOST" >/dev/null 2>&1 || true

# Update /etc/hosts
# 1) Replace any occurrences of the old host token (exact word) with new hostname
# 2) Ensure an entry exists mapping the new static IP to hostname + short alias (if different)
sed -E -i "s/\\b${OLD_HOST}\\b/${NEW_HOST}/g" /etc/hosts

NEW_IP="192.168.3.${OCTET}"
if ! grep -Eq "^[[:space:]]*${NEW_IP}[[:space:]]" /etc/hosts; then
  # Add mapping line; include both FQDN and short alias when they differ
  if [[ "$SHORT_HOST" != "$NEW_HOST" ]]; then
    echo "${NEW_IP} ${NEW_HOST} ${SHORT_HOST}" >> /etc/hosts
  else
    echo "${NEW_IP} ${NEW_HOST}" >> /etc/hosts
  fi
fi

# Netplan apply (this may drop SSH)
echo "Applying netplan..."
netplan apply

echo
echo "Done."
echo "Backups:"
echo "  - ${NETPLAN_FILE}.bak-${TS}"
echo "  - /etc/hosts.bak-${TS}"
echo "  - /etc/hostname.bak-${TS}"
echo "Set hostname to: $(hostname)"
echo "Configured IP: ${NEW_IP}/24"