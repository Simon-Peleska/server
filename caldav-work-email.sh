#!/usr/bin/env bash
# Copies the work email address from Proton Pass to the server, where caldav
# mails appointments in work hours to it as calendar invitations. Run it on the
# laptop (pass-cli logged in) after creating the note:
#   pass-cli item create note --vault-name NixOS --title "caldav work email" --note you@work.example
# Run it again whenever the address changes.
set -euo pipefail

host=admin@178.104.5.193

if ! address=$(pass-cli item view --vault-name NixOS --item-title "caldav work email" --field note); then
  echo "Couldn't read the note 'caldav work email' in the NixOS vault from Proton Pass." >&2
  exit 1
fi
address=$(printf '%s' "$address" | tr -d '[:space:]')
# caldav refuses to start with an address it can't parse, so check here.
if [[ ! $address =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]+$ ]]; then
  echo "The note doesn't hold a plain email address (like you@work.example)." >&2
  exit 1
fi

printf 'WORK_EMAIL=%s\n' "$address" |
  ssh "$host" 'sudo install -D -m 600 /dev/stdin /etc/caldav/work.env && sudo systemctl restart caldav'
echo "Done. The calendar page shows 'Work email: connected' under the suggestions."
