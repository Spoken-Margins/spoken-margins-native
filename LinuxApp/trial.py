"""The two-week trial of check.py (#7291): when it ends, and the count of its log.

The log is the issue's `**Linux app trial**` comments, one for each run that wasn't clean, and the line
`Linux app check: clean` in the bodies of the pull requests whose runs were."""
import datetime, json, pathlib, re, subprocess, sys

HERE = pathlib.Path(__file__).resolve().parent
REPO = "Spoken-Margins/spoken-margins-native"
KINDS = ("real catch", "false alarm", "wrong pass")
ENTRY = re.compile(r"^\*\*Linux app trial\*\* · (%s) · (.*)$" % "|".join(KINDS))
BRANCH = re.compile(r"· branch (\S+)")
CLEAN = re.compile(r"^Linux app check: clean\b", re.M)

def read(path=HERE / "trial.json"):
    """None once the trial is over and the tool is kept, which deletes trial.json."""
    return json.loads(path.read_text()) if path.exists() else None

def notice(trial, today):
    """The line check.py prints before its result."""
    if today < datetime.date.fromisoformat(trial["ends"]):
        return (f"On trial until {trial['ends']} (#{trial['issue']}). A run that isn't clean gets one comment there: "
                "**Linux app trial** · real catch|false alarm|wrong pass · <sha> · branch <name> · <minutes> min")
    return (f"THE TRIAL ENDED ON {trial['ends']}. Run `python3 LinuxApp/check.py --tally`, post the verdict on "
            f"#{trial['issue']}, then keep it, extend it once, or delete LinuxApp/.")

def entries(comments):
    """[(kind, branch or None)] from comments already known to be from a trusted author."""
    found = []
    for body in comments:
        lines = body.strip().splitlines()
        m = ENTRY.match(lines[0].strip()) if lines else None
        if m: found.append((m[1], (b := BRANCH.search(lines[0])) and b[1]))
    return found

def verdict(logged, clean_branches, extended):
    """The issue's rules. Returns (counts, uses, 'keep' | 'extend' | 'delete')."""
    counts = {k: sum(kind == k for kind, _ in logged) for k in KINDS}
    uses = len(set(clean_branches) | {branch for _, branch in logged if branch})
    if counts["real catch"] >= 2 and counts["false alarm"] < counts["real catch"]: return counts, uses, "keep"
    return counts, uses, "extend" if uses < 10 and not extended else "delete"

def api(path, **fields):
    """Every page: `--paginate` can stop after the first without saying so."""
    items, page = [], 1
    while True:
        cmd = ["gh", "api", "-X", "GET", path, "-f", "per_page=100", "-f", f"page={page}"]
        for key, value in fields.items(): cmd += ["-f", f"{key}={value}"]
        got = json.loads(subprocess.run(cmd, check=True, capture_output=True, text=True).stdout)
        got = got["items"] if isinstance(got, dict) else got
        items += got
        if len(got) < 100: return items
        page += 1

def tally():
    sys.path.insert(0, str(HERE.parent / "scripts"))
    from comment_trust import author_login, trusted_author
    trusted = lambda i: trusted_author(i.get("author_association"), author_login(i))
    trial = read()
    if not trial: print("There is no trial: LinuxApp/trial.json is gone."); return
    logged = entries(c["body"] for c in api(f"repos/{REPO}/issues/{trial['issue']}/comments") if trusted(c))
    found = api("search/issues", q=f'repo:{REPO} is:pr "Linux app check" in:body')
    clean = [api_one(f"repos/{REPO}/pulls/{p['number']}")["head"]["ref"] for p in found if trusted(p) and CLEAN.search(p.get("body") or "")]
    counts, uses, say = verdict(logged, clean, trial["extended"])
    print(f"Linux app trial: {uses} branches used it ({len(clean)} pull requests say clean); "
          + ", ".join(f"{n} {k}" for k, n in counts.items()) + f". By the rules of #{trial['issue']}: {say.upper()}.")

def api_one(path):
    return json.loads(subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout)
