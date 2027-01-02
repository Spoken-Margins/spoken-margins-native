# B4 bridge: server (M1)

**Deployed** to the Spoken Margins VPS on 2026-09-28 (details on #190): `https://spokenmargins.proximitytoprogress.com/api/v1/health`. The product moved to `spokenmargins.com` (#3062): `deploy.sh` now serves the site, `/l/`, `/api/` and the bridge manifest on `https://spokenmargins.com` (`www` redirects to it), and keeps the old host serving everything a shipped build, Apple or an old share link fetches (`/api/`, `/l/`, `/bridge/`, `/onboarding/`, `/voices/`, `/assets/`, `/.well-known/`, which are served, not redirected, because the app pins that host and follows no redirects and a redirected cross-origin fetch can fail CORS) while its human pages answer a 301 to the new host with the path kept (`deploy/caddy-legacy-site.caddy`). The app's own server host (`ProductServer.productionHost`) is still the old one until a later build moves it. Deploys run from the Mac with the owner's OK, never from a cloud session.

Design and privacy rules: [DESIGN.md](DESIGN.md). Tracking issue #190.

Needs Go 1.24+. No third-party modules.

```bash
cd research/B4/server && go test ./...                      # unit and end-to-end tests
research/B4/scripts/demo.sh                                 # health, one attested request, block one install, kill switch
CADDY=caddy SMSERVER=smserver research/B4/deploy/test-edit-caddyfile.sh   # Caddyfile edit, validate, local routing
research/B4/deploy/test-server-rollback.sh   # deploy keeps the old smserver and puts it back on rollback
research/B4/deploy/test-remote-root.sh       # the non-root deploy's sudo wrapper and its two on-box scripts
research/B4/deploy/deploy.sh --dry-run <user>@<vps>         # from the Mac: show every change on the box, change nothing
research/B4/deploy/deploy-web.sh --dry-run <user>@<vps>     # from the Mac (fallback): build Web/ and list what would change, change nothing
```

## Web player and website deploys (#4982)

The web player and the website deploy from GitHub, not from the Mac. A merge to `main` that changes `Web/` (or the share-link opener it builds from `server/internal/links/`, or `deploy/deploy-web.sh`) starts `.github/workflows/deploy-web.yml`; one that changes `Site/` (or `scripts/deploy-spoken-margins-site.sh`) starts `.github/workflows/deploy-site.yml`. Each run first comments on the merged PR, @mentioning the owner with what is shipping and a link to the run. Its deploy job then waits in the `web-deploy` or `site-deploy` environment until the owner taps Review deployments and Approve; it runs the same script the Mac runs, with that environment's key for the normal deploy login, and fails unless `scripts/sm_live.py` then reads this commit as live. Nobody needs to remember to run anything; a fix that sits undeployed is a run waiting for the owner's tap. A run can also be started by hand from the Actions tab (Run workflow, on `main`).

The Mac scripts stay as the fallback, for when GitHub Actions is down or the server's key has changed: `deploy-web.sh <user>@<vps>` and `scripts/deploy-spoken-margins-site.sh` work as before. The voice mirror still goes up from the Mac (`scripts/voice-catalog publish --apply`, ops/voice-catalog/README.md); the GitHub site deploy never deletes it. `deploy.sh` (the server itself, Caddy, systemd) still needs a person at a terminal, as below.

The web app (`Web/`, #3020) is served by the same Caddy from `https://app.spokenmargins.com` (the old `app.spokenmargins.proximitytoprogress.com` answers a 301 to it, `deploy/caddy-legacy-web.caddy`): `deploy.sh` adds that site block (`deploy/caddy-web.caddy`, no access log) and an empty `/srv/www/spokenmargins-web`, and `deploy-web.sh` (run by `deploy-web.yml`, above) builds the committed `Web/` with `VITE_RELAY_ORIGIN` set to this server and copies it there. The unit lists both app origins, new and old, in `-relay-origins` and `-link-origins` during the move; the relay still answers 503 until `smserver switch ... relay on`.

## Server access (#2478)

Deploys log in as a normal user (`<user>` above, e.g. `smdeploy`), not as root. The user owns the two web folders (`/srv/www/spokenmargins`, `/srv/www/spokenmargins-web`), so `deploy-web.sh` and `scripts/deploy-spoken-margins-site.sh` need no root. The steps that do (smserver, the Caddy global block, systemd, journald) run through `sudo`, which asks for the user's password at the terminal (`deploy/remote-root.sh`). So a stolen SSH key alone is not root, and a server deploy needs a person at a terminal: an unattended session cannot run `deploy.sh`. `root@<vps>` still works until root login is switched off.

One-time setup, on the box, in this order (about fifteen minutes; keep a second session open the whole time):

1. As root: `bash create-deploy-user.sh --dry-run <user> '<your .pub line>'`, read it, then run it without `--dry-run`. It makes the user, adds it to the sudo group, installs the public key, hands over the two web folders and asks you to choose the sudo password. It does not touch sshd.
2. From the Mac, in a new window: `ssh <user>@<vps>` and `sudo -v` must both work.
3. As root: `bash harden-ssh.sh <user>`. It refuses unless step 2 is true right now, writes one sshd drop-in (`PermitRootLogin no`, `PasswordAuthentication no`), checks what sshd would really use, and reloads. If the check fails it removes the file.
4. From the Mac, in a third window: `ssh <user>@<vps>` works and `ssh root@<vps>` is refused. Then change `User root` to the new user in `~/.ssh/config`.

The host check for kept addresses needs root for some counts: `scp deploy/check-visitor-ips.sh <user>@<vps>:/tmp/ && ssh -t <user>@<vps> 'sudo bash /tmp/check-visitor-ips.sh'`.

`deploy/deploy.sh` without `--dry-run` deploys; the owner approves the dry-run diff first. Admin on the box runs as the service user, e.g. `runuser -u smserver -- smserver switch -public /srv/www/spokenmargins-server attest off`.

Listening maps (#551, DESIGN.md §10) stay off until the owner, on the box: puts `ANTHROPIC_API_KEY=...` in `/etc/smserver/maps.env` (owner root, mode 0600), restarts the service, and runs `smserver switch ... maps on`. `-minimum-build N` (before the service name) also sets that service's `minimumBuild` in the same serial bump; leaving it out keeps the current value and `0` removes it. `smserver takedown-map -state /var/lib/smserver KEY` removes one map at once.

Anonymous tokens (#737, DESIGN.md §11) stay off until the owner runs `smserver switch ... tokens on`. Nothing in the app uses them yet. Their keys and spent records live under `/var/lib/smserver/tokens/`; deleting that folder voids every token issued so far and is otherwise harmless.

Map uploads can require one of those tokens (#743, DESIGN.md §10): `smserver switch ... mapUploadToken on`, with `tokens` also on. Leave it off until an app build sends tokens with its uploads; until then it would refuse every upload.

## Club mailbox (#1799)

`/api/v1/clubs/*` is the club mailbox: a box of sealed packets that members of a club read and add to, with the club's key only in the invite link (`docs/design/club-mailbox.md`, section 5 has the wire format). Nothing is stored but the club id, two hashes of proofs, the sealed header and the sealed posts, in `<state>/clubs/`, with every file time at midnight UTC. It is off until `smserver switch -public DIR clubs on`, and answers 503 `disabled` until then. The request log names every club path as one route, `/api/v1/clubs/*` (and `/c/*` for the invitation page, `GET /c/<id>`: one shell for every well-formed id, never a lookup, no key), and Caddy's error log reduces those paths to the same names (`deploy/caddy-global.caddy`), so deploy that before switching clubs on. The daily sweep ends clubs with no post in their first 7 days or no use in 90, and a disabled club 30 days after it was disabled. `POST /api/v1/clubs/<id>/report` (and `.../report/reason`) reports a club or one post: a post-level report carries the read proof and disables that post (its bytes move to `disabled/<n>`, its place stays as an empty file so numbers keep no gaps); a whole-club report needs only the id and disables the club; an abuse-material report holds the club's ciphertext and the reported invite link for a year in `<state>/clubs-held/` and ends the club (`smserver club ...`, `docs/legal/cybertipline-runbook.md`, "Clubs").

## Reply boxes (#4675)

A share link made by the phone can bring a reply box with it: a club of two that a friend's browser posts sealed answers into and only the sender's phone reads (`docs/design/reply-mailbox.md`; store in `internal/clubs/reply.go`, routes in `internal/api/reply_box.go`). The upload carries the box in four headers (`X-SM-Reply-Id`, `-Read-Hash`, `-Post-Hash`, `-Part`); with all four well formed and the `replies` switch on, the server makes the box after the link stands and is bound to its sender, stores the sealed reply part as `reply` in the link's folder (served at `GET /l/<id>/reply` under the link's CORS, deleted with the link), and answers `"replyBox": true`. A post into a reply box answers `201 {}`, without the answer's number. Anything else makes the link as before. For a box of kind reply every club route (post, list, fetch, report, report reason, and `POST /api/v1/clubs/<id>/close` with the read proof) answers to `replies` instead of `clubs`, so reply boxes work with clubs off and `POST /api/v1/clubs` stays closed. The post route of a reply box, and only it, answers CORS to the `-link-origins` origins, before every check, and refuses posts with `410` once the link has ended, been reported, held or taken down. Caps: 20 answers, 50 MB, 10 MB an answer, inside the clubs' 5 GB. The daily sweep ends a box seven days after its link. It is off until `smserver switch -public DIR replies on`; switching it off stops new boxes, hides every reply part (404) and answers `503 disabled` on the box routes. `smserver replies count -state DIR` prints how many boxes there are and how many have an answer, naming none.

A sender can withdraw their own link (#6274). The phone makes a 32-byte manage secret per link and keeps it; the upload carries only its SHA-256 in the `Sm-Manage-Hash` header (lowercase hex; a header, because an older server ignores it but refuses an unknown multipart part), which the store keeps in the link's `meta.json` as `manageHash` through every later state. The `201` answer then carries `"withdrawable": true`; the app keeps a link's secret, and offers Withdraw for it, only on that word, so a server from before answers without it and its links never show a Withdraw button. `POST /api/v1/links/<id>/withdraw` with `Authorization: Bearer <secret>` answers the same `404 not_found` to a wrong or missing secret, a link made without a hash and an unknown id, and `200 {"withdrawn":true}` to the right secret in every state. Only a live, unheld link changes: its tombstone `{expiresAt, manageHash, withdrawn: true}` is written first, then its packet, preview, reply part and opened marks are deleted in the same call (the owner's ruling, 2026-12-22: delete at once, so a report made afterwards finds nothing to hold). A held, taken-down, disabled or expired link is never changed and its sender is not told. Every read of a withdrawn link answers `410 {"error":"withdrawn"}` (older clients read any 410 as ended), and `GET /l/<id>` says "Your friend withdrew this link". Withdrawals count with link creation, 30 a client network an hour; the request log names the route `/api/v1/links/{id}/withdraw`, and Caddy's error log reduces `/api/v1/links/<id>/…` to `/api/v1/links/*` (`deploy/caddy-global.caddy`). `smserver reports` shows "withdrawn by its sender".

## Feed relay (#2985)

`GET /api/v1/relay?url=<http(s) URL>` fetches one feed or page for the web app when the publisher sends no CORS header. It keeps no URL in any log (the request log names the route only), nothing on disk, and no cookies or listener headers in either direction. It does keep public feeds (RSS, Atom, JSON Feed, XML; never web pages) in memory for up to half an hour (#6458, `internal/relay/cache.go`): fresh for 15 minutes, after which the next request asks the publisher with If-None-Match / If-Modified-Since; an entry is dropped 15 minutes after the last ask, and in any case within half an hour of its download however often it is asked for (the standing list below is the exception), by a sweep that runs every minute whether or not anyone asks; the cache is capped at 256 entries and 96 MB, counting keys and validators (an ETag or Last-Modified over 1 KB is not kept). It never keeps a private-looking link (the same test as SessionKit's ShareableLinkPolicy, `internal/relay/shareable.go`, checked against `Contracts/fixtures/link-policy/shareable-links.json`), a redirect through one, or an answer with Set-Cookie, Cache-Control private/no-store/no-cache, Vary beyond Accept-Encoding, or a status other than 200. A hit carries no cache header, and every answer that downloaded nothing (a hit, a 304, a caller who joined another's fetch, a stored copy or a refusal during Retry-After) is held about as long as a fetch took. That makes probing the cache harder, not impossible: a feed whose content changes within 15 minutes, a slow 304, and our own server's view of each address are not covered. Concurrent requests for one public feed share one fetch, which outlives a caller who leaves while another waits for it and is stopped when the last one leaves, and a 429 or 503 with Retry-After stops requests to the address that answered it until then, for at most 10 minutes; once two addresses of a host have answered so, the whole host is left alone. A stored feed needs no fetch slot. The cache makes no request of its own. It answers the upstream body with its content type, or `{"error": code}`. It needs both `serve -relay-origins https://<web app origin>[,…]` (the origins that get `Access-Control-Allow-Origin`; a request with any other `Origin`, or none, is refused before the hourly limit counts it, so a cross-site `<img>` can't drive the relay, and the web app must be served from a listed origin other than this host) and `smserver switch ... relay on`; with either missing it answers 503 `disabled`. Limits, all in `internal/relay`: ports 80 and 443, public addresses only after resolution (the checked address is the one dialed, and every redirect is re-checked, at most 5), 10 s, 5 MB, a body that still averages under 4 KB/s after 5 s is cut off, feed and HTML types only, 12 fetches in flight, 6 requests in hand per client network (8 per IPv6 /48; once three quarters of the fetches are taken, a network with one in hand waits), and 120 per client per hour. Caddy already proxies `/api/*`. Its error log (a 502 while smserver is down) drops every query string, so the fetched URL never reaches journald; that filter is in `deploy/caddy-global.caddy`, so deploy it before switching the relay on.

**Standing list (`-relay-warm`, off by default).** `serve -relay-warm` keeps the feeds in `internal/relay/standing_feeds.json` warm: about 20 widely followed public feeds, chosen by hand and never from what listeners ask for. Each is asked about once per `-relay-warm-every` (default `3h`, at least `1h`), with a conditional request, at a time jittered by up to 10%, never within a minute of another of the warmer's own requests to its host (a listener's request can come at any time), and only while `smserver switch ... relay on`. At the default that is 20 × 8 = 160 conditional requests a day in all, 8 a day for any one feed. Turning it on is a deploy-time choice: add the flag to the unit's `serve` line.

## Share links (#486)

The `links` service is off by default. Deployment and enabling it stay with the
owner. Set `serve -links-install-url /join/` (the join guide on the page's own host,
#3783), a TestFlight invitation such as `https://testflight.apple.com/join/INVITATION`, or the
app's real `https://apps.apple.com/.../id...` listing; without a valid
install URL the link routes fail closed with 503. Existing config files missing
`links` remain off; `smserver switch -public DIR links on|off` adds the entry.

`POST /api/v1/links` accepts `multipart/form-data` with exactly two parts,
`packet` (at most 20 MiB) and `preview` (at most 16 KiB), in either order. Both
are sealed on the phone (#805, SessionKit's `ShareLinkSealing`): each is
`"SMLINK"`, version 1, the part number (1 preview, 2 packet), a 12-byte nonce,
the AES-256-GCM ciphertext and its 16-byte tag, under a key that travels only in
the link's `#` part. The server checks only that header and the minimum length,
and stores both parts unread; a readable or swapped part is refused (400
`bad_preview` or `bad_packet`). Extra or duplicate parts are rejected. The
response is 201 with `id` (16 random bytes in lowercase hex), `path` (`/l/<id>`)
and `expiresAt` (UTC deadline). Upload attempts are limited to 30 per client
address per hour in memory; a try answered 503 is given back. A client network
may also add 300 MB of links a day (`client_limits.go`); a link made with a
permit counts against its sender's own 300 MB instead. An IPv6 /48 is counted a
second time, at 8 times the requests and twice the bytes. At most 16 packets
arrive at once (`upload_spool.go`): 4 of those slots are kept for uploads with a
permit or a box's post proof, one network holds at most 4, and once half are
taken a network that holds one gets no second. The log says once a day when the
links, the clubs or the reply boxes are 80% full. All stored links together hold at most 5 GiB
(`links.DefaultMaxTotalBytes`, the same as clubs); past it an upload gets 503
`full` until links expire or are taken down, and existing links are served as
before. Held copies have their own cap, below. The sealing vector both sides test against is
`contracts/fixtures/share-link-sealing-vector.json`.

### Sender side of the strike ladder (#2239)

A reported link counts against the install that made it, so the ladder in
`internal/reportrules` (two reported links in 90 days is a strike; pauses of a
week, a month, then permanent) has someone to pause. The flow:

1. The app asks `POST /api/v1/links/sender`, an attested request with no body. The
   answer is `sharingAllowed`, `sharingEnded`, `sharingPausedUntil` when a pause is
   running, `notice` once after a takedown (always "A link you shared was taken down
   after a report", never a category), and, when sharing is allowed, a one-use
   `permit` good for ten minutes (held in memory).
2. The upload carries it as `X-SM-Link-Permit`. The upload stays unattested, so the
   attested request says nothing about what is shared. A bad, spent or stale permit
   is 403 `bad_permit`; a sender struck since the check is 403 `sharing_paused`.
3. The server ties the new link to `HMAC-SHA-256(server key, install key id)` in
   `state/senders/bindings` until the link expires or is reported. The key is made once in
   `state/senders/key` (mode 0600) and has to persist: a pause must outlive a
   restart. A report of that link (`reportLink`, after the takedown) records it in
   the sender's file in `state/senders/senders` and deletes the tie: keyed hashes of link
   ids with times, the ladder step and a "tell them" flag. No category, reporter, content or install key id is kept.
4. A link made without a permit is not attributed and counts against nobody. That is
   today's behaviour and the default, so the app that exists keeps working. With
   `serve -links-require-permit` an upload with none is 403 `permit_required`. The
   app sends permits since #4130, but don't turn it on yet: older builds, phones
   without App Attest and any phone whose sender check fails send none. Follow
   "Turning on link permits" below.

#### Android installs (#6991)

Off until `serve` gets both `-android-service-account` (the JSON key of a service account in the Google Cloud
project linked to the app in Play Console, with the Play Integrity API enabled) and `-android-cert-sha256` (Play's
app signing certificate, from Play Console). The service unit names both, with the key at
`/etc/smserver/play.json` (root:smserver, 0640); until that file exists Android stays off. The app makes a Keystore key and registers it at
`POST /api/v1/attest/android/register` with a Play Integrity token bound to the key and a challenge; only the
Play-installed app on a phone that passes device integrity is accepted. It then signs like an iPhone, may only
ping and ask to make a link, and makes at most 3 links a day in its first week and 10 after. Its sender is the
phone (a keyed hash of Android's ID for the app), so pauses and strikes outlast a reinstall, not a factory reset. Google sees each
integrity request. `-links-require-permit` covers Android uploads as it does iPhone ones. Android ignores the
`links` service's `minimumBuild`, which counts iPhone builds.

#### Turning on link permits (#4134)

Builds 35 to 37 send no permit, and the app before #4134 shows `permit_required` as
"busy" (35) or the generic failure (36). Since #4134 the app shows it as "Links can't
be made from this iPhone right now", with no retry, and a build below the `links`
service's `minimumBuild` hides "Share link" and says to update. Builds 35 and 36
already read `minimumBuild` and hide the button below it (Build 37 has no tag in the
repository; this plan assumes it matches 36). So the order is:

1. Ship build N: the first build with #4134, refuse mode on and the App Attest
   entitlement (#1593). Refuse mode is the app target's Info.plist key
   `SMShareLinkRefuseUnchecked: $(SM_SHARE_LINK_REFUSE_UNCHECKED)` in `project.yml`,
   with the build setting `YES` in the Release configuration only, so Debug and
   Simulator builds keep making links (the Simulator can't attest). Neither is in
   `project.yml` today, which is off.
2. `smserver switch -public DIR -minimum-build N links on`. Older builds lose
   "Share link" and keep "Send as a file".
3. Only then restart `serve` with `-links-require-permit`.
4. To undo, reverse the order: drop `-links-require-permit` first, then lower or
   remove the minimum build (`-minimum-build 0`).

When steps 2 and 3 happen is the owner's call. His answer of 2026-11-21 (option B,
`docs/decisions.md`): keep permits off until he has looked at which builds his testers
are on and says the old ones are gone.

DeviceCheck (#1728) keeps the ladder step across a reinstall. Off by default; start
`serve -devicecheck-key AuthKey_XXXX.p8 -devicecheck-key-id XXXX` (the team id is read
from `-app-id`; `-devicecheck-development` for debug builds) to turn it on. Deploy a server with the `deviceCheck` flag (below) before turning it on. Until some
sender has been struck, nothing changes and nobody is asked for anything (the marker is
the empty file `state/senders/ladder`). After the first strike, a sender check whose signed body
says `{"deviceCheck": true}` (the app can make a token) and carries none is answered
`{"deviceCheckWanted": true}` and nothing else, no permit. The app repeats it with
`{"deviceCheck": true, "deviceCheckToken": "<base64>"}`; the server reads
the device's two bits at Apple and, bit 0 the low one, 00 clean, 01 strike 1, 10 strike 2,
11 ended: bits above this install's step raise it (a reinstall cannot skip a step, and 11
stays ended), and a step above the bits is written (a failed write is tried again at the
next check). The token is used for those calls and dropped: not stored, not logged, not
in an error. Apple unreachable or refusing the server's own key: the check is answered
from this server's record and counted as `devicecheck_unavailable` in the abuse log; a
token Apple refuses is 400 `bad_device_token`. A check without the flag (every build shipped before it, which can't read
`deviceCheckWanted`) is never asked and is answered from this server's record, so a
reinstalled struck phone on such a build starts clean until `minimumBuild` moves past it.
The 11 bits end link sharing only; the
reporter rule in #1728's 2026-11-05 comment (turn off *receiving*, not reporting) has no
bit and is not built. Known limits: the bits are written at the struck install's next check (the server has no token when a report arrives), so a struck listener who reinstalls before that install checks again starts clean; once any sender is struck, every sender check that carries the `deviceCheck` flag is asked for a token and read at Apple (one call each), while a check without it (every build shipped before #1728) is answered from the server's own record; Apple's reply for a bad token is taken as a 400, and a plain-text 200 that is neither bits nor "Failed to find bit state" fails open (not checked against Apple's live error table). A pause is a second record here, not in the bits, so a reinstall
clears a running pause but not the strike.

What this does not do: there is no server-signed "sharing paused until" token; the
pause date lives here beside the keyed sender hash and the app only shows it. A reinstall
makes a new install key and so a new sender here. Sealed-sender tags
(#1728, 2026-11-05) are not built. The daily sweep deletes ties past link expiry, drops reported links
past 90 days, and deletes a clean sender's file; a sender on the ladder keeps theirs.

`GET /l/<id>` serves a page shell with the install link and the report form,
and no Margin, title or excerpt. Its module (`/l/share-link-page.mjs`, with
`/l/share-link-open.mjs`, both embedded in the binary) fetches the sealed bytes
from `GET /l/<id>/preview`, opens them with the key from `location.hash`, and
shows the Margins as text. The page checks what the server can no longer read:
a source title, at least one Margin, and the excerpt ceilings of 500 code points
before a Margin and 120 after it (the app's `ExcerptCapRule`, #2237). It leaves
out a source URL with a query, credentials or fragment. `GET /l/<id>/packet`
downloads the unchanged sealed packet, which the app opens with the same key.
No source audio is served or fetched.

A web app on another origin reads the packet and preview only if the server is
started with `serve -link-origins https://web.example.com[,…]` (#3013). Empty,
the default, sends no CORS headers anywhere. A listed origin, matched exactly as
the browser sends it, gets `Access-Control-Allow-Origin` on those two GET routes
(errors included, so the app can tell 410 from a network failure), and their
`OPTIONS` preflight allows `GET` with no extra headers. Every answer on them says
`Vary: Origin`. Credentials are never allowed, and uploads, reports and the page
itself never answer CORS. A bad entry (a wildcard, a path, upper case, a default
port, `null`) stops the server rather than being skipped.
The report form posts one fixed reason (`privacy`, `copyright`, `harmful`, `spam`
or `other`) to `/l/<id>/report`; reports join the existing hourly abuse log with
an `id` field, without a reporter address. Request logs use `/l/*` for all link
paths, including packet downloads and reports. Caddy does the same on errors.

Expiry is 30 days after creation, rounded up to the hour (#7214). Reads answer
410 at the deadline; the existing daily sweep deletes the packet and preview,
retaining only expiry metadata to continue answering 410. It deletes that too 90
days after the link's expiry (the id then answers 404), unless the link is held. `smserver takedown -state DIR ID` removes a
link immediately. Data files are private (0600 under 0700 directories), separate
from the public web root. Pending uploads are unpublished and cleaned on failure;
the daily sweep also removes interrupted uploads older than an hour.

`smserver reports -state DIR [-since 24h] [-category C]` lists the filed report
records (reference, date, category, link id, what the link is now, written reason)
so the owner can see them; it flags a reported link that is `STILL SERVED`, never
opens content, and shows a pasted key as `[link removed]` (#2846).

A link reported to the CyberTipline is the one exception to the 30 days (#2235):
`smserver hold -state DIR -report REPORTID [-link-file FILE|-] ID` takes it down,
moves its packet, preview and the reported full link into `links-held` beside the
links folder (0700, no read call in the server), and the daily sweep deletes it one
year later, logging each event without content in `links-held/access.log`.
`smserver show-reported-link -state DIR ID` prints only the reported links of a held link (never the packet or preview) and logs the read (#3120).
`smserver release-hold -state DIR -reason TEXT ID` ends a hold early. The owner's
steps are in `docs/legal/cybertipline-runbook.md`.

The report form is public, so holds are bounded (#3120): a held link keeps up to
five different reported links (`reported-link`, `reported-link-2` ...), and the
form's holds are capped at 500 items, 5 GiB, 50 a UTC day and 5 a day per client
network. Past a cap the link is disabled (`Store.Disable`: dark at once, content
and the reported link kept for 30 days), the server log says `HOLD CAP REACHED` and
`links-held/access.log` gets a `cap` line, and the owner runs `smserver hold`,
which the caps do not limit.

Privacy-page wording is an unpublished HTML-comment draft in
`Site/privacy/index.html`. No server deployment or site publication is part of
this change.
