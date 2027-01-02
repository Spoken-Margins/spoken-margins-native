#!/usr/bin/env bash
# Tests edit-caddyfile.sh against a stand-in for the VPS Caddyfile (made up
# here; the real one holds a basic-auth hash and never leaves the box).
#   CADDY=/path/to/caddy research/B4/deploy/test-edit-caddyfile.sh
# With CADDY set it also runs `caddy validate` on every candidate and serves
# the candidate locally in front of a real smserver to check the routes. With
# neither set those parts are skipped, and the last line says so. What stays
# checked without Caddy: the text of the privacy log filter in the candidate.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "${work}"' EXIT
pass=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
die() { echo "FAIL $*" >&2; exit 1; }

cat >"${work}/live" <<'CADDY'
# stand-in for /etc/caddy/Caddyfile
proximitytoprogress.com {
	route {
		handle /private/* {
			basic_auth {
				owner $2a$14$notARealHashJustAPlaceholderForTheTestXXXXXXXXXXXXXXXXXX
			}
			respond "private"
		}
		handle {
			respond "home"
		}
	}
}

spokenmargins.proximitytoprogress.com {
  root * /srv/www/spokenmargins
  encode gzip
  file_server
}

other.proximitytoprogress.com {
	reverse_proxy 127.0.0.1:8787
}
CADDY

edit() { "${here}/edit-caddyfile.sh" "$1" "$2" 8795 /srv/www/spokenmargins-server; }
validate() {
  [[ -n "${CADDY:-}" ]] || return 0 # reported as skipped at the end
  "${CADDY}" validate --adapter caddyfile --config "$1" >"${work}/validate.log" 2>&1 || { cat "${work}/validate.log"; die "caddy validate $1"; }
}

edit "${work}/live" "${work}/c1" || die "plain block refused"
grep -q '^{$' <(head -1 "${work}/c1") || die "global block not first"
# The privacy filter: without Caddy to run it, check that the candidate's
# global block (up to its closing brace) still names every field it must
# strip, so deleting one is noticed even where Caddy isn't installed.
global_block="$(sed -n '1,/^}$/p' "${work}/c1" | sed 's/^[[:space:]]*//')"
for filter_line in \
  'log default {' 'level INFO' 'format filter {' 'wrap json' \
  'request>remote_ip delete' 'request>remote_port delete' 'request>client_ip delete' \
  'request>headers delete' 'request>tls delete' \
  'request>uri regexp (^/api/v1/maps/|^/api/v1/clubs/|^/api/v1/links/|^/api/v1/stories/|^/l/|^/c/|[?]).* $1*'; do
  grep -qxF -e "${filter_line}" <<<"${global_block}" || die "log filter line missing from the global block: ${filter_line}"
done
grep -q 'reverse_proxy 127.0.0.1:8795' "${work}/c1" || die "port not rendered"
grep -q 'root \* /srv/www/spokenmargins-server' "${work}/c1" || die "server root not rendered"
grep -q 'handle /l/\*' "${work}/c1" || die "share link routing missing"
grep -q 'handle /c/\*' "${work}/c1" || die "club invite page routing missing"
grep -Fq 'request>uri regexp (^/api/v1/maps/|^/api/v1/clubs/|^/api/v1/links/|^/api/v1/stories/|^/l/|^/c/|[?]).* $1*' "${work}/c1" || die "share link, episode and query privacy filter missing"
# Everything outside the managed blocks is byte-for-byte unchanged.
diff <(sed -n '/^proximitytoprogress.com {/,/^}/p;/^other.proximitytoprogress.com {/,/^}/p' "${work}/live") \
  <(sed -n '/^proximitytoprogress.com {/,/^}/p;/^other.proximitytoprogress.com {/,/^}/p' "${work}/c1") >/dev/null ||
  die "other site blocks changed"
validate "${work}/c1"
ok "plain site block becomes the managed one; other sites untouched"

edit "${work}/c1" "${work}/c2" || die "rerun refused"
cmp -s "${work}/c1" "${work}/c2" || { diff -u "${work}/c1" "${work}/c2"; die "rerun is not idempotent"; }
ok "rerun on its own output changes nothing"

"${here}/edit-caddyfile.sh" "${work}/c1" "${work}/c3" 8796 /srv/www/spokenmargins-server
grep -q '127.0.0.1:8796' "${work}/c3" && ! grep -q '127.0.0.1:8795' "${work}/c3" || die "port change not applied"
ok "rerun with another port replaces the managed blocks"

# The managed site blocks (#3062): the product host, www, the web listener
# and the old web host are added at the end once, exactly as their templates
# have them; the old host's block is replaced in place.
block() { awk -v open="$1 {" '$0 == open { on = 1 } on { print } on && $0 == "}" { exit }' "$2"; }
render_old() { sed -e 's|@PORT@|8795|g' -e 's|@SERVER_ROOT@|/srv/www/spokenmargins-server|g' "$1"; }
for pair in "spokenmargins.com:caddy-site.caddy" "www.spokenmargins.com:caddy-www.caddy" \
  "app.spokenmargins.com:caddy-web.caddy" "app.spokenmargins.proximitytoprogress.com:caddy-legacy-web.caddy"; do
  name="${pair%%:*}" template="${pair#*:}"
  [[ "$(grep -cxF -e "${name} {" "${work}/c1")" == 1 ]] || die "${name} block not added exactly once"
  cmp -s <(block "${name}" "${work}/c1") <(render_old "${here}/${template}") || die "${name} block differs from ${template}"
done
cmp -s <(block spokenmargins.proximitytoprogress.com "${work}/c1") <(render_old "${here}/caddy-legacy-site.caddy") || die "old host block differs from caddy-legacy-site.caddy"
grep -q '^other.proximitytoprogress.com {$' "${work}/c1" || die "other site lost when the blocks were added"
! block app.spokenmargins.com "${work}/c1" | grep -qE '^[[:space:]]*log' || die "web app block must not write an access log"
# Old host: what a shipped build or Apple fetches is served, never redirected;
# only human pages redirect, to the new host with the path kept.
old_block="$(block spokenmargins.proximitytoprogress.com "${work}/c1")"
for served in 'handle /l/\*' 'handle /c/\*' 'handle /api/\*' 'handle @smpublic' 'handle @machine' '@aasa path /.well-known/apple-app-site-association'; do
  grep -q -e "${served}" <<<"${old_block}" || die "old host must still serve: ${served}"
done
grep -qF '@machine path /api/* /l/* /c/* /bridge/* /onboarding/* /voices/* /assets/* /.well-known/*' <<<"${old_block}" || die "old host machine paths changed"
grep -qF 'redir https://spokenmargins.com{uri} permanent' <<<"${old_block}" || die "old host must 301 other paths to spokenmargins.com with the path kept"
grep -qF 'redir https://spokenmargins.com{uri} permanent' <(block www.spokenmargins.com "${work}/c1") || die "www must 301 to spokenmargins.com"
grep -qF 'redir https://app.spokenmargins.com{uri} permanent' <(block app.spokenmargins.proximitytoprogress.com "${work}/c1") || die "old web host must 301 to app.spokenmargins.com"
# The product host serves the same machine routes and never redirects.
new_block="$(block spokenmargins.com "${work}/c1")"
for served in 'handle /l/\*' 'handle /c/\*' 'handle /api/\*' 'handle @smpublic'; do
  grep -q -e "${served}" <<<"${new_block}" || die "product host must serve: ${served}"
done
! grep -q 'redir' <<<"${new_block}" || die "product host must not redirect"
# A quote link (#6376, #7025) is plain files: Site/q/ on this host, q/index.html in the web build. No rule here may
# take /q over, or the page would wait on a person installing it.
web_block="$(block app.spokenmargins.com "${work}/c1")"
! grep -qE '(^|[[:space:]])/q(/|[[:space:]]|$)' <<<"${new_block}${web_block}" || die "a quote link is served as files, with no /q rule"
sed 's|max-age=31536000|max-age=1|' "${work}/c1" >"${work}/web-old"
edit "${work}/web-old" "${work}/web-new" || die "managed web block refused"
cmp -s "${work}/c1" "${work}/web-new" || { diff -u "${work}/c1" "${work}/web-new"; die "managed web block not replaced in place"; }
ok "managed blocks: new hosts added once, old hosts keep machine paths and redirect the rest, rerun replaces in place"

# HSTS (#6194): every site block this script writes tells browsers to stay on
# https for a year, host only. includeSubDomains would bind the box's other
# subdomains and preload is the owner's call, so neither may appear.
hsts='header Strict-Transport-Security "max-age=31536000"'
for name in spokenmargins.com www.spokenmargins.com app.spokenmargins.com \
  spokenmargins.proximitytoprogress.com app.spokenmargins.proximitytoprogress.com; do
  # One tab: at site level, so a nested handle can't hide it from some answers.
  [[ "$(block "${name}" "${work}/c1" | grep -cxF -e "$(printf '\t')${hsts}")" == 1 ]] ||
    die "${name} block must send ${hsts} once, at site level"
done
! grep -qiE 'includeSubDomains|preload' <(grep -i 'Strict-Transport-Security' "${work}/c1") ||
  die "HSTS must not carry includeSubDomains or preload"
ok "every managed site block sends Strict-Transport-Security, host only"

# Content-Security-Policy (#6272). The web app's host sends one at site level,
# so the share-link page and every asset carry it; the site sends one on its
# static pages. Neither allows eval or inline script except by hash, both
# forbid framing, and every inline script the policy must let run (the ink
# animations the web app frames, the site's inline scripts) has its hash in
# it, so changing one without the policy fails here, not in a listener's
# browser. Web/e2e/csp.ts runs every web journey under the web host's line.
repo="$(cd "${here}/../../.." && pwd)"
csp_check() { # <caddy file> <need site level: yes|no> <html files with inline scripts that must run...>
  python3 - "$@" <<'PY' || die "Content-Security-Policy in $(basename "$1")"
import base64, hashlib, re, sys
caddy, site_level, pages = sys.argv[1], sys.argv[2] == "yes", sys.argv[3:]
text = open(caddy, encoding="utf-8").read()
lines = re.findall(r'^(\t+)header Content-Security-Policy "([^"]+)"$', text, re.M)
if len(lines) != 1:
    sys.exit(f"want one Content-Security-Policy line, found {len(lines)}")
tabs, policy = lines[0]
if site_level and tabs != "\t":
    sys.exit("the policy must be at site level (one tab), so a nested handle can't hide it")
directives = {d.split()[0]: d.split()[1:] for d in (part.strip() for part in policy.split(";")) if d}
problems = []
if directives.get("frame-ancestors") != ["'none'"]:
    problems.append("frame-ancestors must be 'none'")
if "'unsafe-eval'" in policy:
    problems.append("no 'unsafe-eval'")
script = directives.get("script-src") or directives.get("default-src") or []
if "'unsafe-inline'" in script or "*" in script or "https:" in script or "data:" in script:
    problems.append(f"script-src must not allow inline, any host or data: ({' '.join(script)})")
if directives.get("object-src") != ["'none'"]:
    problems.append("object-src must be 'none'")
for page in pages:
    html = open(page, encoding="utf-8").read()
    for attrs, body in re.findall(r"<script(\s[^>]*)?>(.*?)</script>", html, re.S):
        if attrs and "src=" in attrs:
            continue
        digest = "'sha256-" + base64.b64encode(hashlib.sha256(body.encode()).digest()).decode() + "'"
        if digest not in script:
            problems.append(f"inline script in {page} needs {digest} in script-src")
if problems:
    sys.exit("; ".join(problems))
PY
}
csp_check "${here}/caddy-web.caddy" yes "${repo}/Design/ink-journeys/index.html"
site_pages=()
while IFS= read -r page; do site_pages+=("${page}"); done < <(find "${repo}/Site" -name '*.html' | sort)
csp_check "${here}/caddy-site.caddy" no "${site_pages[@]}"
# The static pages' handle is the one that serves /srv/www/spokenmargins.
awk '/^\t\thandle \{$/ { on = 1; body = "" } on { body = body $0 "\n" } on && /^\t\t\}$/ { on = 0; if (body ~ /root \* \/srv\/www\/spokenmargins\n/) print body }' \
  "${here}/caddy-site.caddy" | grep -q '^			header Content-Security-Policy ' ||
  die "caddy-site.caddy: the site's policy must sit in the static pages' handle, not on smserver's /l/ and /c/ pages"
ok "Content-Security-Policy: web host at site level, site's static pages; no eval, no inline script but by hash, no framing"

# A deployed pre-move Caddyfile (old site and old web blocks written by the
# previous script) migrates in place: the old blocks become the legacy ones.
cat >"${work}/premove" <<'OLD'
proximitytoprogress.com {
	respond "home"
}

spokenmargins.proximitytoprogress.com {
	# managed-by: spokenmargins-server (research/B4/deploy/deploy.sh)
	encode gzip
	file_server
}

app.spokenmargins.proximitytoprogress.com {
	# managed-by: spokenmargins-web (research/B4/deploy/deploy.sh)
	root * /srv/www/spokenmargins-web
	file_server
}
OLD
edit "${work}/premove" "${work}/postmove" || die "pre-move managed blocks refused"
[[ "$(grep -c '^app.spokenmargins.proximitytoprogress.com {$' "${work}/postmove")" == 1 ]] || die "old web block duplicated by the move"
grep -qF 'redir https://app.spokenmargins.com{uri} permanent' "${work}/postmove" || die "old web block not turned into a redirect"
grep -q '^spokenmargins.com {$' "${work}/postmove" && grep -q '^www.spokenmargins.com {$' "${work}/postmove" || die "new hosts not added"
ok "a deployed pre-move Caddyfile migrates in place"

# A refusal is exit status 2 with the "refusing:" message and no candidate
# file; a crash (any other status) or a half-written candidate is a failure.
expect_refusal() {
  local name="$1" file="$2" status=0
  rm -f "${work}/out"
  edit "${file}" "${work}/out" 2>"${work}/err" || status=$?
  [[ "${status}" -eq 2 ]] || die "${name}: exit status ${status}, want 2 (refused): $(cat "${work}/err")"
  grep -q '^edit-caddyfile: refusing: ' "${work}/err" || die "${name}: no refusal message: $(cat "${work}/err")"
  [[ ! -e "${work}/out" ]] || die "${name}: refused, but a candidate file was written"
  ok "refuses: ${name} ($(sed 's/^edit-caddyfile: refusing: //' "${work}/err"))"
}
sed 's|^  file_server$|  file_server\n  header X-Extra 1|' "${work}/live" >"${work}/extra"
expect_refusal "site block with an extra directive" "${work}/extra"
{ printf '{\n\temail owner@example.com\n}\n\n'; cat "${work}/live"; } >"${work}/global"
expect_refusal "an existing global block it didn't write" "${work}/global"
grep -v '^spokenmargins' "${work}/live" | sed '/^  root \* \/srv\/www\/spokenmargins$/,/^}$/d' >"${work}/nosite"
expect_refusal "no site block" "${work}/nosite"
{ cat "${work}/live"; printf '\nspokenmargins.proximitytoprogress.com {\n  file_server\n}\n'; } >"${work}/twice"
expect_refusal "two site blocks" "${work}/twice"
{ cat "${work}/live"; printf '\napp.spokenmargins.com {\n\trespond "someone else"\n}\n'; } >"${work}/webforeign"
expect_refusal "a web app block it didn't write" "${work}/webforeign"
{ cat "${work}/live"; printf '\nspokenmargins.com {\n\trespond "someone else"\n}\n'; } >"${work}/siteforeign"
expect_refusal "a product host block it didn't write" "${work}/siteforeign"
{ cat "${work}/c1"; printf '\n'; cat "${here}/caddy-web.caddy"; } >"${work}/webtwice"
expect_refusal "two web app blocks" "${work}/webtwice"
rm -f "${work}/out"
status=0
"${here}/edit-caddyfile.sh" "${work}/live" "${work}/out" '8795; rm -rf /' /srv/x 2>"${work}/err" || status=$?
[[ "${status}" -eq 2 ]] && grep -q '^edit-caddyfile: refusing: port' "${work}/err" && [[ ! -e "${work}/out" ]] || die "bad port: exit ${status}: $(cat "${work}/err")"
ok "refuses: a port that isn't a number"
status=0
"${here}/edit-caddyfile.sh" "${work}/live" "${work}/out" 8795 '/srv/x; rm -rf /' 2>"${work}/err" || status=$?
[[ "${status}" -eq 2 ]] && grep -q '^edit-caddyfile: refusing: server root' "${work}/err" && [[ ! -e "${work}/out" ]] || die "bad server root: exit ${status}: $(cat "${work}/err")"
ok "refuses: a server root that isn't a plain absolute path"

if [[ -n "${CADDY:-}" && -n "${SMSERVER:-}" ]]; then
  # Serve the candidate on loopback: same blocks, site address swapped.
  root="${work}/server-root" site="${work}/site" web="${work}/web"
  mkdir -p "${site}/q" "${web}/assets" "${web}/q"
  echo "site quote page" >"${site}/q/index.html"
  echo "quote page" >"${web}/q/index.html"
  echo "site index" >"${site}/index.html"
  echo "web index" >"${web}/index.html"
  echo "self.x=1" >"${web}/sw.js"
  echo "a=1" >"${web}/assets/index-abc123.js"
  "${SMSERVER}" switch -public "${root}" attest on >/dev/null
  sed -e 's|^spokenmargins.com {|http://127.0.0.1:18443 {|' \
    -e "s|/srv/www/spokenmargins-server|${root}|" -e "s|root \* /srv/www/spokenmargins\$|root * ${site}|" \
    -e 's|^proximitytoprogress.com {|http://127.0.0.1:18444 {|' -e 's|^other.proximitytoprogress.com {|http://127.0.0.1:18445 {|' \
    -e 's|^app.spokenmargins.com {|http://127.0.0.1:18446 {|' -e 's|^spokenmargins.proximitytoprogress.com {|http://127.0.0.1:18447 {|' \
    -e 's|^www.spokenmargins.com {|http://127.0.0.1:18448 {|' -e 's|^app.spokenmargins.proximitytoprogress.com {|http://127.0.0.1:18449 {|' -e "s|/srv/www/spokenmargins-web\$|${web}|" \
    -e 's|^{$|{\n\tadmin off|' "${work}/c1" >"${work}/local"
  "${CADDY}" run --adapter caddyfile --config "${work}/local" >"${work}/caddy.log" 2>&1 &
  sleep 1.5
  code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
  [[ "$(code http://127.0.0.1:18443/api/v1/config.json)" == 200 ]] || die "config.json not served while smserver is down"
  [[ "$(code http://127.0.0.1:18443/)" == 200 ]] || die "site root not served"
  # The old hosts: machine paths served, pages and the old web host redirected with the path kept.
  [[ "$(code http://127.0.0.1:18447/api/v1/config.json)" == 200 ]] || die "old host must still serve config.json"
  [[ "$(code http://127.0.0.1:18447/privacy/)" == 301 ]] || die "old host must 301 a page"
  curl -sI http://127.0.0.1:18447/privacy/ | grep -qi '^location: https://spokenmargins.com/privacy/' || die "old host redirect lost the path"
  [[ "$(code http://127.0.0.1:18447/l/8badf00d8badf00d8badf00d8badf00d)" == 502 ]] || die "old host must proxy /l/, not redirect it"
  curl -sI http://127.0.0.1:18448/privacy/ | grep -qi '^location: https://spokenmargins.com/privacy/' || die "www must 301 with the path kept"
  curl -sI http://127.0.0.1:18449/x?y=1 | grep -qi '^location: https://app.spokenmargins.com/x?y=1' || die "old web host must 301 with path and query"
  # HSTS on every served host and kind of answer: a page, a proxied route
  # with smserver down, the share-link page and each redirect (#6194).
  hsts_on() { curl -sI "$1" | tr -d '\r' | grep -qix 'strict-transport-security: max-age=31536000' || die "no HSTS header on $1"; }
  for url in http://127.0.0.1:18443/ http://127.0.0.1:18443/api/v1/config.json http://127.0.0.1:18443/l/8badf00d8badf00d8badf00d8badf00d \
    http://127.0.0.1:18446/ http://127.0.0.1:18446/l/abc http://127.0.0.1:18446/assets/index-abc123.js \
    http://127.0.0.1:18447/privacy/ http://127.0.0.1:18447/api/v1/config.json http://127.0.0.1:18448/privacy/ http://127.0.0.1:18449/x; do
    hsts_on "${url}"
  done
  ! curl -sI http://127.0.0.1:18445/ | grep -qi '^strict-transport-security' || die "a site block the script doesn't manage gained HSTS"
  # The policies served (#6272): the web app's page, a share link's page and an
  # asset; the site's pages; never the site's /l/ (smserver sends its own).
  csp_of() { curl -sI "$1" | tr -d '\r' | grep -ic '^content-security-policy:.*frame-ancestors '"'"'none'"'"'' || true; }
  for url in http://127.0.0.1:18446/ http://127.0.0.1:18446/l/abc http://127.0.0.1:18446/assets/index-abc123.js http://127.0.0.1:18443/; do
    [[ "$(csp_of "${url}")" == 1 ]] || die "want one Content-Security-Policy with frame-ancestors 'none' on ${url}"
  done
  [[ "$(curl -sI http://127.0.0.1:18446/l/abc | tr -d '\r' | grep -i '^content-security-policy:')" == \
    "$(curl -sI http://127.0.0.1:18446/ | tr -d '\r' | grep -i '^content-security-policy:')" ]] || die "a share link's page must get the same policy as the app"
  curl -sI http://127.0.0.1:18446/l/abc | grep -qi '^referrer-policy: no-referrer' || die "a share link's page lost Referrer-Policy: no-referrer"
  # A quote link (#7025): a folder on each host, so file serving alone answers /q (on to /q/, the # part kept by the
  # browser) and /q/.
  for port in 18443 18446; do
    [[ "$(code "http://127.0.0.1:${port}/q")" == 308 ]] || die "/q must go on to /q/ on port ${port}"
    curl -sI "http://127.0.0.1:${port}/q" | tr -d '\r' | grep -qiE '^location: /?q/$' || die "/q must go to q/ on port ${port}"
    [[ "$(csp_of "http://127.0.0.1:${port}/q/")" == 1 ]] || die "a quote link's page must carry the host's policy"
  done
  [[ "$(curl -s http://127.0.0.1:18446/q/)" == "quote page" ]] || die "web quote page not served"
  [[ "$(curl -s http://127.0.0.1:18443/q/)" == "site quote page" ]] || die "site quote page not served"
  [[ "$(csp_of http://127.0.0.1:18443/l/8badf00d8badf00d8badf00d8badf00d)" == 0 ]] || die "the site's policy must not cover smserver's /l/ pages"
  [[ "$(curl -s http://127.0.0.1:18446/)" == "web index" ]] || die "web app not served"
  curl -sI http://127.0.0.1:18446/sw.js | grep -qi '^cache-control: no-cache' || die "sw.js must be no-cache"
  curl -sI http://127.0.0.1:18446/assets/index-abc123.js | grep -qi '^cache-control: public, max-age=31536000, immutable' || die "hashed assets must be immutable"
  ! curl -sI http://127.0.0.1:18446/ | grep -qi '^server:' || die "web app sends a Server header"
  curl -s -X POST -H 'X-SM-Key-Id: SECRETKEYID' http://127.0.0.1:18443/api/v1/ping >/dev/null
  linkid=8badf00d8badf00d8badf00d8badf00d
  [[ "$(code http://127.0.0.1:18443/l/${linkid})" == 502 ]] || die "link should 502 with smserver down"
  clubid=c1ab0c1ab0c1ab0c1ab0c1ab0c1ab0c1
  [[ "$(code http://127.0.0.1:18443/c/${clubid})" == 502 ]] || die "club invite page should 502 with smserver down, not fall to the static site"
  mapkey=5ec2e7a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1
  [[ "$(code http://127.0.0.1:18443/api/v1/maps/${mapkey})" == 502 ]] || die "map fetch should 502 with smserver down"
  [[ "$(code http://127.0.0.1:18443/api/v1/health)" == 502 ]] || die "api should 502 with smserver down"
  storyid=5707125707125707125707125707125a
  [[ "$(code -X POST http://127.0.0.1:18443/api/v1/stories/${storyid}/fetch)" == 502 ]] || die "story fetch should 502 with smserver down"
  relayurl='https%3A%2F%2Ffeeds.example%2Fprivate%3Ftoken%3DRELAYSECRET'
  [[ "$(code "http://127.0.0.1:18443/api/v1/relay?url=${relayurl}")" == 502 ]] || die "relay should 502 with smserver down"
  "${SMSERVER}" serve -listen 127.0.0.1:8795 -state "${work}/state" -public "${root}" >/dev/null 2>&1 &
  sleep 0.5
  [[ "$(curl -s http://127.0.0.1:18443/api/v1/health)" == *'"status":"ok"'* ]] || die "health not proxied to smserver"
  sleep 0.5
  grep -q 'http.log.error' "${work}/caddy.log" || die "expected a 502 error line to inspect"
  ! grep -qE 'SECRETKEYID|remote_ip|client_ip|"headers"' "${work}/caddy.log" || die "Caddy error log leaked IP or headers"
  ! grep -q "${linkid}" "${work}/caddy.log" || die "Caddy error log leaked a share link id"
  grep -q '"uri":"/l/\*"' "${work}/caddy.log" || die "share link not logged as /l/*"
  ! grep -q "${clubid}" "${work}/caddy.log" || die "Caddy error log leaked a club id"
  grep -q '"uri":"/c/\*"' "${work}/caddy.log" || die "club invite page not logged as /c/*"
  ! grep -q "${mapkey}" "${work}/caddy.log" || die "Caddy error log leaked an episode key"
  grep -q '"uri":"/api/v1/maps/\*"' "${work}/caddy.log" || die "map fetch not logged as /api/v1/maps/*"
  ! grep -q "${storyid}" "${work}/caddy.log" || die "Caddy error log leaked a story id"
  grep -q '"uri":"/api/v1/stories/\*"' "${work}/caddy.log" || die "story fetch not logged as /api/v1/stories/*"
  ! grep -qE 'RELAYSECRET|url=' "${work}/caddy.log" || die "Caddy error log leaked a relay URL"
  grep -q '"uri":"/api/v1/relay?\*"' "${work}/caddy.log" || die "relay not logged as /api/v1/relay?*"
  grep 'http.log.error' "${work}/caddy.log" | head -1 | grep -q '^{' || die "error log is not JSON"
  ok "served locally: config.json with smserver down, site, /api proxied, error log JSON without IP, headers, episode keys or relay URLs"
fi
if [[ -z "${CADDY:-}" ]]; then
  echo "SKIPPED caddy validate of every candidate (set CADDY)"
fi
if [[ -z "${CADDY:-}" || -z "${SMSERVER:-}" ]]; then
  echo "SKIPPED serving the candidate locally: routes, and the error log's lack of IPs, headers and episode keys (set CADDY and SMSERVER)"
  echo "${pass} checks passed, but not the Caddy ones above"
else
  echo "${pass} checks passed"
fi
