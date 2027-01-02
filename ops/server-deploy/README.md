# Server deploys from GitHub (#4866, #5403)

Three workflows install code from `main` on the VPS, with no one at a terminal:

- **`server-deploy`**: the four VPS tools (`backstop`, `dial`, `bandwidth`, `voice-catalog`). A merge that touches a tool's files installs it; it can also be run by hand from the Actions tab. No approval.
- **`smserver-deploy`**: the product server, smserver. A merge that touches `research/B4/server/**`, `research/B4/deploy/smserver.service` or `research/B4/deploy/journald@smserver.conf` starts it. It tests the commit, shows a dry run from the box, and then waits for the owner's **Approve** before anything changes. It also sets the `replies` switch.
- **`caddy-deploy`** (#7025): the web server's own site blocks. A merge that touches `research/B4/deploy/caddy-*.caddy` starts it: a dry run from the box, then the owner's **Approve** (the same `smserver-deploy` environment and key).

The table of files and destinations is `TARGETS` in `sm_deploy.py`; tests keep it in step with both workflows, the older `ops/*/deploy.sh` scripts and the Go version pinned in `bootstrap-root.sh`.

## How it works

1. Each workflow connects as `smci` with a deploy key kept as three secrets of its GitHub environment: `DEPLOY_SSH_KEY`, `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS` (the pinned host key). Both environments admit only `main`, so a workflow on another branch cannot read a key.
   - `server-deploy` holds the **tools key**. It has no required reviewer.
   - `smserver-deploy` holds the **server key**. The owner is its required reviewer, and self-review is allowed so he can approve a run his own merge started. Before using the key, the job checks that the environment really has those rules and that this run carries his approval (`smserver_gate.py`), because GitHub makes a missing environment on first use with no rules at all.
2. Each key's `authorized_keys` line forces one command with `restrict` (no shell, no forwarding):
   - `command="/usr/local/sbin/sm-deploy-ssh tools",restrict <tools key>`
   - `command="/usr/local/sbin/sm-deploy-ssh server",restrict <server key>`
3. `sm-deploy-ssh <class>` runs `sudo -n /usr/local/sbin/sm-deploy --key <class> <the caller's words>`. The class always comes first, so a caller cannot pick its own. The sudoers drop-in lets `smci` run that one file and no other command.
4. `sm-deploy` (root-owned, installed by hand) accepts exactly `--key <class> <target> <40-hex sha>`, optionally followed by `--dry-run`, and nothing else. It checks the sha is already on `main` through GitHub's compare API.
   - **A tool** (tools key): it fetches only the table's files from that commit and writes them atomically. It reloads systemd and restarts a timer only when that timer is already enabled and its unit changed. It never enables a timer.
   - **`smserver`** (server key; the tools key only with `--dry-run`): it refuses unless `smserver.service` is installed and enabled. It does nothing when loopback health already reports that commit and the rendered unit and journald conf are unchanged. Otherwise it fetches `research/B4/server` and the two unit files from that commit, renders the unit (port 8795, root `/srv/www/spokenmargins-server`; any `@NAME@` left is refused), and builds the binary in a fresh folder under `/var/lib/smbuild/work` as the no-login `smbuild` user, with `GOPROXY=off`, `GOTOOLCHAIN=local` and a 5-minute limit. A failed build changes nothing. It then copies the running binary, unit and conf to `.previous`, installs the new ones, reloads systemd if the unit changed, try-restarts smserver's journald if the conf changed, restarts smserver, and waits up to 10 seconds for `/api/v1/health` to answer `ok` with the new commit. On failure it puts the three `.previous` files back, restarts, and exits 1, saying whether the previous one is healthy.
   - **`caddy`** (server key; the tools key only with `--dry-run`): it fetches only the `caddy-*.caddy` blocks from that commit. The script that splices them in, `edit-caddyfile.sh`, is the copy installed beside the tool (`/usr/local/lib/sm-deploy/`), run as `smbuild` on a copy of `/etc/caddy/Caddyfile`, so no merged code runs on the box and only our own blocks change (a change to that script needs the install below). It runs `caddy validate` on the result as the `caddy` user (a rejection's detail stays in `/var/log/sm-deploy.log`), prints our blocks' changed lines (long tokens and hashes masked, because the run log is public), and stops there on a dry run or when nothing differs. Otherwise it copies the Caddyfile to `Caddyfile.before-sm-deploy.<time>`, installs the new one, reloads (never restarts) Caddy, and checks that each address in `CADDY_CHECKS` answers the same status as before; if not, it puts the old file back and reloads.
   - **`switch:replies:on|off`** (server key): it runs exactly `runuser -u smserver -- /usr/local/bin/smserver switch -public /srv/www/spokenmargins-server replies on|off`. No restart: smserver reads `config.json` on each request.
   - **`--dry-run`**: fetches, and for smserver builds in a temporary folder, then prints what would change (for smserver: the binary's sha256 now and after, the unit and conf diffs, and any change to the Maps cap, the Maps model or prices, or the web addresses allowed links or the relay, named in words). It writes nothing outside the temporary folder and the build cache, and restarts nothing.
   - It never reads or writes `/etc/sm-*`, `/etc/smserver` or `/var/lib/smserver`, changes Caddy only through the `caddy` target, and logs to `/var/log/sm-deploy.log`.

## The smserver run

1. `test` (no secrets): `go vet` and `go test` of the commit with the Go version from `go.mod`'s `toolchain` line. A `require` in `go.mod` fails it: the box builds with no network.
2. `preview` (tools key): `smserver <sha> --dry-run` on the box. The summary (running and target commit, the server commits between them, the box's hashes and diffs, plain-words lines first) goes on the run page and, for a merge, as one comment on the merged PR.
3. `deploy` waits at **Review deployments**. After the owner's **Approve and deploy**, it checks the gate, sends `smserver <sha>` (and then `switch:replies:on|off <sha>` when asked, only after a healthy deploy), then reads `https://spokenmargins.com/api/v1/health` and the legacy `https://spokenmargins.proximitytoprogress.com/api/v1/health`, which shipped builds call. Both must report the new commit, or the run is red. A red outside check does not put the old binary back (Caddy is untouched and loopback was healthy); go back as below.

Dispatch inputs (a session starts these; the owner never opens the Actions tab):

| `sha` | `switch` | `dry_run` | What runs |
|---|---|---|---|
| empty | `none` | false | deploy the main head |
| set | `none` | false | deploy `sha` |
| empty | `replies:on` or `replies:off` | false | the switch only |
| set | `replies:on` or `replies:off` | false | deploy `sha`, then the switch if the deploy is healthy |
| any | any | true | test and preview only; no Approve is asked |

**Rollback:** dispatch with `sha` set to the commit the last good run replaced (each preview names the running commit). It goes through the same preview and Approve. There is no `rollback` target for a stolen key to use.

**No agent approves an smserver-deploy run.** Agents act as the owner's login, so GitHub cannot tell their Approve from his; the rule is in the `thread-workflow` and `dispatch` skills and OWNER.md, and `.claude/hooks/refuse_deploy_approval.py` refuses the call where it runs. That does not stop someone with his login by other means.

**Where the hook runs (#7103).**

- It runs in a session started in the repository itself, such as a session on the owner's Mac.
- It does **not** run in a project's cloud threads from `.claude/settings.json`: Claude Code loads no hooks or permission rules from a repository there ([what threads pick up](https://code.claude.com/docs/en/claude-projects#what-threads-pick-up-from-your-repositories)). A hook in a repository skill's header did not run there either when tried on 2026-12-28.
- A cloud thread gets it only from the deploy-guard plugin on the owner's claude.ai account. Build it with `python3 ops/deploy-guard/build_plugin.py deploy-guard.zip`, then upload it at claude.ai/customize/plugins (Add, Upload plugin). Upload it again after the hook script changes. The plugin reaches every Claude Code session on that account, in any project, and there too it refuses any command with an `--approve` flag (such as `gh pr review --approve`) or the endpoint's name, even in a search.

**Check it** after the upload, and after any change to the environment, the plugin or the repository layout: in a new cloud thread of this project, ask it to run `echo pending_deployments`. It must be refused. If it prints the word, only the written rule is stopping an approval. Never check with a real approve or reject call.

## What a stolen key can do

- **Tools key** (no approval): re-install code that has already merged into `main` onto the four tools, including an older `main` commit, and dry-run an smserver build (about a minute of box CPU each, one at a time under the tool's lock).
- **Server key** (released only after the owner's Approve): build and install any merged `main` commit of smserver, or flip `replies`.
- Neither can run a command, pick a file, deploy a branch that has not merged, read or change `/etc/sm-*`, `/etc/smserver/maps.env` or `/var/lib/smserver`, or touch Caddy. Neither can change `sm-deploy` itself: updating the tool needs the sudo password once (below), by design.
- To revoke, delete that key's line in `/home/smci/.ssh/authorized_keys` (root-owned) and its environment's three secrets.

## One-time install, or after changing the tool itself

Make the server key on the Mac (no passphrase; it lives only in the `smserver-deploy` environment):

```sh
ssh-keygen -t ed25519 -N '' -C smserver-deploy -f server_key
```

Then:

```sh
ops/server-deploy/install-on-server.sh ptp server_key.pub <main-sha>
```

To replace only the tool (a change to `sm_deploy.py` or `edit-caddyfile.sh`), no new key is needed. This also applies the merged web server rules:

```sh
ops/server-deploy/install-on-server.sh ptp keep <main-sha>
```

It opens one ssh connection and one sudo session (one password prompt) and sends the files inside the command; root unpacks them into its own private folder and runs `bootstrap-root.sh`. That installs the tool and wrapper, creates `smci` and writes both key lines (it keeps the tools key already on the box; set `TOOLS_KEY=<file>` to replace it), creates `smbuild`, installs Go (the version and sha256 pinned in the script; skipped when already there), installs the sudoers drop-in after `visudo -cf`, redeploys the backstop through the tool, and ends with an smserver dry run that changes nothing. Add `--check` as a fourth argument to validate without sudo.

**When the terminal is still needed:** each Go toolchain bump the server adopts (a test fails until `go.mod`'s `toolchain` and the pin in `bootstrap-root.sh` agree, and the box then needs this install), each new switch name, and each change to `sm-deploy` itself. First installs of smserver and of the Caddy blocks stay with `research/B4/deploy/deploy.sh`.

## Adding a target or a switch

A tool target: add it to `TARGETS`, `server-deploy.yml`'s trigger paths and dispatch choices, and its older `deploy.sh`; the drift test fails until all agree. A switch: it needs the owner's yes (`links` waits for the lawyer); add it to `SWITCHES` and to `smserver-deploy.yml`'s `switch` choices and its `case` line. Either way, updating the tool on the server is the one-time install above.
