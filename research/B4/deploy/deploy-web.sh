#!/usr/bin/env bash
# Deploys the web app (Web/, a static Vite PWA, #3020) to the VPS. The normal route is .github/workflows/deploy-web.yml,
# which runs this after the owner approves (#4982). By hand, from the Mac, as the fallback:
#
#   research/B4/deploy/deploy-web.sh --dry-run <user>@<vps>   # build, then list what would change; change nothing
#   research/B4/deploy/deploy-web.sh <user>@<vps>             # copy it (after the owner approves the dry run)
#
# <user> is the normal deploy login (#2478, research/B4/README.md "Server access"); it must own the web folder, and
# needs no root here. root@<vps> still works.
#
# Run deploy.sh first: it adds the Caddy block that serves /srv/www/spokenmargins-web as
# https://app.spokenmargins.com (caddy-web.caddy) and creates the folder.
#
# It builds Web/ as committed at HEAD (git archive, so uncommitted edits never ship) in a temporary
# folder, with VITE_RELAY_ORIGIN set to the share-link server, and copies the result with rsync. Files
# are compared by content; new files land together at the end (--delay-updates) and old ones are
# removed after that, so a page mid-load never finds half a build.
#
# The web app can't create share links: that code is removed from Web/, not switched off (#3542). The
# script also refuses a build that carries a test relay origin.
#
# Environment: SM_SSH_KEY, SM_RELAY_ORIGIN (default https://spokenmargins.com).
set -euo pipefail
IFS=$'\n\t'

dry_run=0
if [[ "${1:-}" == --dry-run ]]; then dry_run=1; shift; fi
[[ $# -eq 1 ]] || { echo "usage: $0 [--dry-run] <ssh-host>" >&2; exit 2; }
host="$1"
web_host="app.spokenmargins.com"
web_root="/srv/www/spokenmargins-web"
relay_origin="${SM_RELAY_ORIGIN:-https://spokenmargins.com}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(git -C "${here}" rev-parse --show-toplevel)"

die() { printf 'deploy-web: %s\n' "$*" >&2; exit 1; }
# The site deploy rsyncs --delete into /srv/www/spokenmargins and smserver
# owns /srv/www/spokenmargins-server; this must never point at either.
[[ "${web_root}" =~ ^/srv/www/[A-Za-z0-9._-]+$ && "${web_root}" != /srv/www/spokenmargins && "${web_root}" != /srv/www/spokenmargins-server ]] ||
  die "web root ${web_root} must be its own folder under /srv/www"
[[ "${relay_origin}" =~ ^https://[a-z0-9.-]+$ ]] || die "relay origin ${relay_origin} is not https://host"

ssh_cmd=(ssh)
rsync_ssh="ssh"
if [[ -n "${SM_SSH_KEY:-}" ]]; then
  [[ "${SM_SSH_KEY}" != *[[:space:]]* ]] || die "SM_SSH_KEY path must not contain spaces"
  ssh_cmd+=(-i "${SM_SSH_KEY}" -o IdentitiesOnly=yes)
  rsync_ssh="ssh -i ${SM_SSH_KEY} -o IdentitiesOnly=yes"
fi

stage="$(mktemp -d "${TMPDIR:-/tmp}/sm-web-deploy.XXXXXX")"
trap 'rm -rf "${stage}"' EXIT

commit="$(git -C "${repo}" rev-parse --short HEAD)"
if [[ -n "$(git -C "${repo}" status --porcelain -- Web)" ]]; then
  echo "note: Web/ has uncommitted changes; they are not deployed"
fi
echo "== build Web/ at ${commit} (relay ${relay_origin})"
# Everything the build reads from outside Web/ comes along: the share-link page's opener from the server's tree (only
# its .mjs files are read), the Margins control center cases that vite.config.ts reads, and the owner-approved ink
# animations the friend's "See what it does" imports as they are (#5802, Web/src/app/screens/AnswerOffer.tsx).
# scripts/deploy_check.py and deploy-web.yml's push paths list the same folders; test_deploy_check.py fails if
# vite.config.ts reads a file not listed here, or if the push paths leave out one deploy_check.py lists (#6065).
sources=(Web research/B4/server/internal/links Contracts/fixtures/margins-control-center Design/ink-journeys)
git -C "${repo}" archive HEAD "${sources[@]}" | tar -x -C "${stage}"
if ! (cd "${stage}/Web" && npm ci --no-audit --no-fund --loglevel=error &&
  VITE_RELAY_ORIGIN="${relay_origin}" npm run build -- --outDir "${stage}/dist" --emptyOutDir) >"${stage}/build.log" 2>&1; then
  tail -30 "${stage}/build.log" >&2
  die "build failed; nothing was copied"
fi
dist="${stage}/dist"
# The page a share link opens (#2168): https://app.spokenmargins.com/l/<id>#<key> serves link.html, which is the app's
# own page with a <base href="/">, because the build's URLs are relative and /l/<id> is one folder down.
# link.html also carries the share link's preview card tags (#5271), the same block the link server's own pages carry,
# because Apple's link preview may follow the hand-over to this page. index.html, the listener's home page, does not.
if [[ -f "${dist}/index.html" ]]; then
  base_tag='<base href="/" />'
  preview_tags="${stage}/research/B4/server/internal/links/card/preview-tags.html"
  [[ -s "${preview_tags}" ]] || die "the preview card tags (${preview_tags#"${stage}/"}) are missing from the archive"
  grep -q '<head>' "${dist}/index.html" || die "index.html has no <head> to put the base tag in"
  grep -q '</head>' "${dist}/index.html" || die "index.html has no </head> to put the preview card tags before"
  # The tags go last in the head, so <meta charset> stays within the first 1024 bytes.
  awk -v tag="${base_tag}" -v tags="${preview_tags}" '/<\/head>/ && !tagged { while ((getline line < tags) > 0) print "    " line; tagged = 1 } { print } /<head>/ && !done { print "    " tag; done = 1 }' "${dist}/index.html" >"${dist}/link.html"
  grep -qF -- "${base_tag}" "${dist}/link.html" || die "link.html did not get its base tag"
  grep -qF -- 'property="og:image"' "${dist}/link.html" || die "link.html did not get the preview card tags"
  ! grep -qF -- 'property="og:image"' "${dist}/index.html" || die "index.html carries the share link's preview card tags"
  # A quote link (#6376, docs/quote-links.md) opens https://app.spokenmargins.com/q#…: a folder holding the same page,
  # so the web server's plain file serving answers it (it sends /q on to /q/, and the browser keeps the # part). No
  # web server rule, which only a person with the server's password could install (#7025).
  mkdir -p "${dist}/q"
  cp "${dist}/link.html" "${dist}/q/index.html"
fi
[[ -f "${dist}/q/index.html" ]] || die "build is missing q/index.html, the page a quote link opens"
[[ -f "${dist}/index.html" && -f "${dist}/link.html" && -f "${dist}/sw.js" && -f "${dist}/manifest.webmanifest" ]] || die "build is missing index.html, link.html, sw.js or the manifest"
grep -rqF -- "${relay_origin}" "${dist}/assets" || die "the relay origin is not in the build; VITE_RELAY_ORIGIN was not applied"
! grep -rqE -- 'relay\.test|127\.0\.0\.1:4174' "${dist}" || die "the build carries a test relay origin"
# What scripts/sm_live.py reads to say which commit is live and when it went up (#3872).
printf '{"commit":"%s","deployed_at":"%s"}\n' "${commit}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"${dist}/deploy.json"
echo "built: $(find "${dist}" -type f | wc -l | tr -d ' ') files, $(du -sk "${dist}" | cut -f1) KB"

rsync_opts=(-rlc --delete-delay --delay-updates --chmod=D755,F644 --itemize-changes -e "${rsync_ssh}")
if "${ssh_cmd[@]}" "${host}" "test -d '${web_root}'"; then
  # A folder deploy.sh made as root is not writable by the normal deploy login; say so now, not as an rsync error.
  "${ssh_cmd[@]}" "${host}" "test -w '${web_root}'" ||
    die "${host} cannot write to ${web_root}. On the server, as root: chown -R <deploy user> ${web_root} (create-deploy-user.sh does it)"
  root_exists=1
else
  # 255 is ssh's own failure, not the test's answer: don't report a missing folder for a server that wasn't reached.
  (($? != 255)) || die "the server was never reached (ssh failed), so nothing on it changed"
  root_exists=0
fi
if ((dry_run)); then
  rsync_opts+=(--dry-run)
  if ((!root_exists)); then
    # rsync can't compare against a folder that isn't there; every file would be new.
    echo "== ${web_root} doesn't exist on ${host} yet (deploy.sh creates it), so every file would be new:"
    (cd "${dist}" && find . -type f | sed 's|^\./|  new |' | sort)
    echo "== dry run finished. Nothing on ${host} was changed. Rerun without --dry-run once the owner approves."
    exit 0
  fi
  echo "== would copy to ${host}:${web_root} (>f = new or changed file, *deleting = removed)"
else
  ((root_exists)) || die "${web_root} doesn't exist on ${host}; run deploy.sh first"
  echo "== copying to ${host}:${web_root}"
fi
rsync "${rsync_opts[@]}" "${dist}/" "${host}:${web_root}/"

if ((dry_run)); then
  echo "== dry run finished. Nothing on ${host} was changed. Rerun without --dry-run once the owner approves."
  exit 0
fi
echo "== checking from this machine"
for path in / /l/0123456789abcdef0123456789abcdef /q/ /sw.js /manifest.webmanifest; do
  echo "$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "https://${web_host}${path}" || true) https://${web_host}${path}"
done
echo "== deployed ${commit} to https://${web_host}/"
