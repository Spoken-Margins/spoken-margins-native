#!/usr/bin/env bash
# Waits until the server answers on its SSH port, before a deploy step sends it anything (#6960).
#
#   ops/server-deploy/wait-for-server.sh <user@host | host>
#
# It only opens a TCP connection and closes it: no key, no login, no command. So retrying here can never repeat a step
# that already changed the server. When every try fails, the last line says the server was never reached.
#
# Environment (for tests): SM_REACH_TRIES (6), SM_REACH_TIMEOUT seconds per try (15), SM_REACH_PAUSE seconds between
# tries (30), SM_REACH_PORT (22), SM_REACH_IP_URL (where this machine's address is asked; empty: don't ask).
set -euo pipefail

[[ $# -eq 1 && -n "$1" ]] || { echo "::error::usage: wait-for-server.sh <user@host>; the server was never contacted, nothing on it changed."; exit 2; }
host="${1#*@}"
[[ "${host}" =~ ^[A-Za-z0-9.:-]+$ ]] || { echo "::error::that is not a host name; the server was never contacted, nothing on it changed."; exit 2; }
tries="${SM_REACH_TRIES:-6}"
per_try="${SM_REACH_TIMEOUT:-15}"
pause="${SM_REACH_PAUSE:-30}"
port="${SM_REACH_PORT:-22}"

for ((try = 1; try <= tries; try++)); do
  # The host and port are arguments of the inner shell, never text in its script.
  if timeout "${per_try}" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "${host}" "${port}" 2>/dev/null; then
    ((try == 1)) || echo "The server answered on try ${try} of ${tries}."
    exit 0
  fi
  echo "Try ${try} of ${tries}: the server did not answer on port ${port}."
  ((try == tries)) || sleep "${pause}"
done
# Some hosted runners' addresses can't reach the server at all, for the whole job (#6960): print this one's, so the
# server's side can be checked, and say what gets a different machine.
ip_url="${SM_REACH_IP_URL-https://checkip.amazonaws.com}"
if [[ -n "${ip_url}" ]]; then
  echo "This runner's address: $(curl -fsS --max-time 10 "${ip_url}" 2>/dev/null || echo unknown)"
fi
echo "Waiting does not help a machine the server's side refuses; re-running the failed jobs gets another one."
echo "::error::The server was never reached (${tries} tries), so nothing on it changed."
exit 1
