#!/bin/sh
# Runs as root on the server, once, from install-on-server.sh. Usage: bootstrap-root.sh [--check] <stage-dir> <main-sha>
# Installs the deploy tool and its forced-command wrapper, the `smci` user with two deploy keys (one class each), the
# `smbuild` user and Go for smserver builds (#5403), and a sudoers drop-in that lets `smci` run the tool and nothing
# else. Then redeploys the dispatch backstop through the tool and dry-runs an smserver build (changes nothing).
#
# Keys: <stage>/server_key.pub is the new server key (one line). The tools key is <stage>/tools_key.pub when given,
# else the key already on the box's smci line, so the existing server-deploy secret keeps working unchanged. The
# server key is kept the same way when server_key.pub isn't given (a later install of a new tool, #7025).
set -eu
# Go for smserver builds: must equal research/B4/server/go.mod's toolchain line (a test checks). The sha256 is the
# one https://go.dev/dl/?mode=json&include=all publishes for go<version>.linux-amd64.tar.gz.
go_version=1.27.5
go_sha256=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
check=0
if [ "${1:-}" = --check ]; then check=1; shift; fi
stage=${1:?stage dir}
sha=${2:?main sha}
key_line='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-[a-z0-9]+|sk-[a-z0-9@.-]+) [A-Za-z0-9+/=]+( .*)?$'
one_key() { # one_key FILE: exactly one public key line
  [ -f "$1" ] && [ "$(wc -l < "$1" | tr -d ' ')" = 1 ] && grep -Eq "$key_line" "$1" ||
    { echo "$(basename "$1") must be exactly one public key line" >&2; exit 1; }
}
if [ ! -f "$stage/tools_key.pub" ]; then
  # The tools key already on the box: the old single line, or the tools line of a later install.
  sed -n -E 's/^command="\/usr\/local\/sbin\/sm-deploy-ssh( tools)?",restrict //p' /home/smci/.ssh/authorized_keys 2>/dev/null |
    head -1 > "$stage/tools_key.pub"
  if [ "$check" = 1 ] && [ ! -s "$stage/tools_key.pub" ]; then echo "ssh-ed25519 KEPTTOOLS" > "$stage/tools_key.pub"; fi
  [ -s "$stage/tools_key.pub" ] || { echo "no tools_key.pub given and no tools key on the box's smci line" >&2; exit 1; }
fi
keep_server=0
if [ ! -f "$stage/server_key.pub" ]; then
  keep_server=1
  sed -n -E 's/^command="\/usr\/local\/sbin\/sm-deploy-ssh server",restrict //p' /home/smci/.ssh/authorized_keys 2>/dev/null |
    head -1 > "$stage/server_key.pub"
  # --check runs without root and can't read the box's key lines; the real run does, and must find one.
  if [ "$check" = 1 ]; then echo "ssh-ed25519 KEPTSERVER" > "$stage/server_key.pub"; fi
  [ -s "$stage/server_key.pub" ] || { echo "no server_key.pub given and no server key on the box's smci line" >&2; exit 1; }
fi
one_key "$stage/server_key.pub"
one_key "$stage/tools_key.pub"
cmp -s "$stage/tools_key.pub" "$stage/server_key.pub" && { echo "the tools and server keys must differ" >&2; exit 1; }
case "$go_sha256" in *[!0-9a-f]*|'') echo "Go sha256 not pinned" >&2; exit 1 ;; esac
[ ${#go_sha256} -eq 64 ] || { echo "Go sha256 not pinned" >&2; exit 1; }
if [ "$check" = 1 ]; then
  # Dry run, no root and no changes: the same inputs are validated so a real run does not fail on them.
  for f in sm_deploy.py sm-deploy-ssh sm-deploy.sudoers bootstrap-root.sh edit-caddyfile.sh server_key.pub tools_key.pub; do test -s "$stage/$f"; done
  sh -n "$stage/sm-deploy-ssh"
  sh -n "$stage/bootstrap-root.sh"
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$stage/sm_deploy.py"
  cp "$stage/sm-deploy.sudoers" "$stage/sudoers.check"
  visudo -cf "$stage/sudoers.check"
  command -v useradd install visudo base64 python3 systemctl curl sha256sum tar runuser >/dev/null
  case "$sha" in *[!0-9a-f]*|'') echo "bad sha" >&2; exit 1 ;; esac
  [ ${#sha} -eq 40 ]
  echo "CHECK OK"
  exit 0
fi
if id smci >/dev/null 2>&1; then usermod -s /bin/sh -d /home/smci -p '*' smci; else useradd --system --create-home --home-dir /home/smci --shell /bin/sh -p '*' smci; fi
chown root:root /home/smci
chmod 755 /home/smci
install -d -m 755 -o root -g root /home/smci/.ssh
{
  printf 'command="/usr/local/sbin/sm-deploy-ssh tools",restrict %s\n' "$(cat "$stage/tools_key.pub")"
  printf 'command="/usr/local/sbin/sm-deploy-ssh server",restrict %s\n' "$(cat "$stage/server_key.pub")"
} > "$stage/authorized_keys"
install -d -m 755 -o root -g root /usr/local/lib/sm-deploy
install -m 644 -o root -g root "$stage/edit-caddyfile.sh" /usr/local/lib/sm-deploy/edit-caddyfile.sh
# The tool being replaced is kept beside the new one, to copy back if the new one misbehaves.
if [ -f /usr/local/sbin/sm-deploy ] && ! cmp -s /usr/local/sbin/sm-deploy "$stage/sm_deploy.py"; then cp -p /usr/local/sbin/sm-deploy /usr/local/sbin/sm-deploy.previous; fi
# The new tool, its wrapper and the two key lines go in back to back: the old key line has no class, and the new
# wrapper refuses a line without one.
install -d -m 755 -o root -g root /usr/local/sbin
install -m 755 -o root -g root "$stage/sm_deploy.py" /usr/local/sbin/sm-deploy
install -m 755 -o root -g root "$stage/sm-deploy-ssh" /usr/local/sbin/sm-deploy-ssh
install -m 644 -o root -g root "$stage/authorized_keys" /home/smci/.ssh/authorized_keys
# smserver builds (#5403): a system user with no login and no sudo that owns only its home, and a pinned Go.
if ! id smbuild >/dev/null 2>&1; then
  useradd --system --home-dir /var/lib/smbuild --no-create-home --shell /usr/sbin/nologin -p '*' smbuild
fi
install -d -m 700 -o smbuild -g smbuild /var/lib/smbuild /var/lib/smbuild/work
if [ "$(cat /usr/local/go/VERSION 2>/dev/null | head -1)" != "go$go_version" ]; then
  curl -fsSL --max-time 300 -o "$stage/go.tgz" "https://go.dev/dl/go$go_version.linux-amd64.tar.gz"
  echo "$go_sha256  $stage/go.tgz" | sha256sum -c - >/dev/null || { echo "Go download failed its sha256 check" >&2; exit 1; }
  rm -rf /usr/local/go.new /usr/local/go.old
  mkdir /usr/local/go.new
  tar -xzf "$stage/go.tgz" -C /usr/local/go.new --strip-components=1
  [ -d /usr/local/go ] && mv /usr/local/go /usr/local/go.old
  mv /usr/local/go.new /usr/local/go
  rm -rf /usr/local/go.old "$stage/go.tgz"
fi
/usr/local/go/bin/go version
install -m 440 -o root -g root "$stage/sm-deploy.sudoers" /etc/sudoers.d/.sm-deploy.new
visudo -cf /etc/sudoers.d/.sm-deploy.new
mv /etc/sudoers.d/.sm-deploy.new /etc/sudoers.d/sm-deploy
sudo -l -U smci | grep -q sm-deploy
/usr/local/sbin/sm-deploy --key tools backstop "$sha"
echo "== smserver dry run (changes nothing)"
/usr/local/sbin/sm-deploy --key server smserver "$sha" --dry-run
if [ "$keep_server" = 1 ]; then
  # Run by hand to add the caddy target (#7025): apply it now, so this one password also puts the merged web server
  # rules live. It backs the Caddyfile up and puts it back if a site answers differently.
  echo "== web server rules"
  /usr/local/sbin/sm-deploy --key server caddy "$sha"
fi
echo "bootstrap done"
