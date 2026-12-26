#!/bin/sh
# One-time install of the deploy tool on the VPS, with ONE sudo password prompt.
# Usage: ops/server-deploy/install-on-server.sh <ssh-host> <server-public-key-file|keep> <main-sha> [--check]
# The server key is the smserver-deploy environment's key (#5403); `keep` leaves the one already on the box, and then
# also applies the merged web server rules (#7025). The tools key already on the box's smci line is
# kept; to replace it too, set TOOLS_KEY=<public-key-file>. With `--check` it validates everything on the server
# without sudo and changes nothing.
# One ssh connection, one sudo session: the files travel inside the command as a base64 tar, and root unpacks them
# into its own private folder and runs bootstrap-root.sh there. (A first version used four connections in a row and
# the server reset the sudo session after the password.)
set -eu
host=${1:?usage: install-on-server.sh <ssh-host> <server-public-key-file|keep> <main-sha> [--check]}
pub=${2:?server public key file}
sha=${3:?main sha}
mode=${4:-}
here=$(cd "$(dirname "$0")" && pwd)
[ "$pub" = keep ] || [ -f "$pub" ] || { echo "no such public key: $pub" >&2; exit 1; }
case $sha in *[!0-9a-f]*|'') echo "main sha must be 40 hex characters" >&2; exit 1 ;; esac
[ ${#sha} -eq 40 ] || { echo "main sha must be 40 hex characters" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/sm_deploy.py" "$here/sm-deploy-ssh" "$here/sm-deploy.sudoers" "$here/bootstrap-root.sh" "$here/../../research/B4/deploy/edit-caddyfile.sh" "$work/"
files="sm_deploy.py sm-deploy-ssh sm-deploy.sudoers bootstrap-root.sh edit-caddyfile.sh"
if [ "$pub" != keep ]; then
  cp "$pub" "$work/server_key.pub"
  files="$files server_key.pub"
fi
if [ -n "${TOOLS_KEY:-}" ]; then
  [ -f "$TOOLS_KEY" ] || { echo "no such public key: $TOOLS_KEY" >&2; exit 1; }
  cp "$TOOLS_KEY" "$work/tools_key.pub"
  files="$files tools_key.pub"
fi
# shellcheck disable=SC2086
payload=$(COPYFILE_DISABLE=1 tar --no-xattrs -C "$work" -cf - $files | base64 | tr -d '\n')
remote="d=\$(mktemp -d /tmp/sm-deploy-install.XXXXXX) && echo $payload | base64 -d | tar -xf - -C \$d && sh \$d/bootstrap-root.sh \$d $sha; rc=\$?; rm -rf \$d; exit \$rc"
if [ "$mode" = --check ]; then
  remote="d=\$(mktemp -d /tmp/sm-deploy-check.XXXXXX) && echo $payload | base64 -d | tar -xf - -C \$d && sh \$d/bootstrap-root.sh --check \$d $sha; rc=\$?; rm -rf \$d; exit \$rc"
  exec ssh "$host" "$remote"
fi
exec ssh -t "$host" "sudo -p 'sudo password for %p: ' sh -c '$remote'"
