# User-flow map and the whole-app audit

`user-flow.json` places every listener-facing feature in the listener's journey: which use case it serves, at which stage (new, familiar, expert), the state the listener is in when they reach it, the state it leaves them in, what it produces, and where that output goes next. `scripts/flow_audit.py` scores every feature against the checklist below. The rules are code, so the same map always gives the same findings; the judgement lives in the map, where every record cites its `file:line` and issue and is reviewed like any other change.

It exists because features were being designed and built in the scope of one issue. On 2026-12-06 the owner exported his listening signals from Settings, handed the file to an outside chatbot, and got back a web page he could not bring into the app. The button was a research tap for `research/D3` (#483) that three later Designs left "unchanged" in Settings while each added its own door for sending listening data to an AI (#4683, #5472, #4050). The same day he found that his ask, in his words "talk to an AI about a subject or topic that I was interested in. Then it would collate a bunch of primary sources and then put margins on them to help me skim to the interesting parts", had shipped as three separate pieces (#5474, #5475, #5604), none of which joins topic, sources, stops and the queue. The flow map in `Design/flow-map/` counts taps between screens; this map asks what each feature is for in the listener's life.

## The map

- **stages**: `new` (first session: empty Library, no Margin), `familiar` (has items, has played, has made Margins, knows the tabs), `expert` (has routines: follows, collections, exports, sharing, AI, rules).
- **use_cases**: `all` (every listener), `podcasts`, `articles`, `papers`, `pkm` (notes), `friends`, `book_club`, `your_ai`, `meetings`, `books_elsewhere`. Each lists its states in order, from "has nothing" to "has a routine". The personas in `docs/design/first-run-personas.md` (P1 to P9) map onto these: P1 `all`, P2 `friends`, P3 and P6 `papers`, P4 `papers` and `friends`, P5 `pkm`, P7 `book_club`, P8 `meetings`.
- **states**: one sentence each, from the listener's side.
- **new_listener_path**: the screens a listener passes through in their first session. A feature on one of these is in front of a new listener.
- **features**: one record per listener-facing feature. The fields:
  - `job`: the job in the listener's words. Features that do the same job carry the same job string, which is how the audit finds two doors for one job.
  - `use_cases`, `stage` (the earliest stage that needs it) and `shown_from` (the earliest stage at which the app shows it).
  - `before` and `after`: states. `passes` lists states it carries the listener through on the way.
  - `entry`: the screen (a `Design/flow-map/flow-map.json` screen id or a file), taps from launch, and a `file:line`.
  - `output`: `kind` is `none`, `in_app` or `leaves_app`. For `leaves_app`, either `returns_via` names the feature that brings the result back, or `terminal` says why the job truly ends outside (the vault is the destination; a bug report goes to the developer). Never write "none" in `terminal`; leave it null so the audit sees the gap.
  - `feeds` and `fed_by`: the features whose input this one's output becomes, and the reverse.
  - `siblings`: features that overlap it.
  - `role`: `step` (moves the listener on), `control` (a setting or a control used while doing something else, like the player or a privacy switch) or `recovery` (what happens when something fails). Controls and recovery screens are not held to F1, F5 and F6.
  - `distinct_because`: when a feature shares a job with others on purpose, the one-line reason (it starts outside the app; it is a different destination). A feature with a reason does not count as an extra door.
  - `origin` (the issue that created it, whether it was `product`, `research`, `diagnostic` or `owner-prototype`, and whether it had a **Design**), `status`, `notes`.

## The checklist

Every feature is scored on these. A design pass answers each for the feature it designs, and the audit checks them all at once.

1. **F1 Placed.** It sits between two states of a use case. A step that leaves the listener where they were and produces nothing has no place.
2. **F2 Shown at the right time.** It is in front of the listener only from the stage that needs it. Fails when it sits on a new listener's path (`new_listener_path`) though only a familiar or expert listener can use it. Merely reachable behind Settings or a menu is a warning (F2w).
3. **F3 Loop closed.** When its output leaves the app, the result comes back into the app (`returns_via`), or the job truly ends outside (`terminal`). A file handed to the share sheet with no way back and no destination is a failure.
4. **F4 One door per job.** Three or more features doing one job with no stated reason to differ fail; two are a warning (F4w). Merge doors, or write down why each exists.
5. **F5 Next step.** Something carries the listener on from where the feature leaves them: a feature that starts from that state, or one that takes its output. A job that ends outside the app passes.
6. **F6 Joined up** (warning). Its output feeds another feature, or it takes one's. A lonely feature is often a missed combination.
7. **F7 Made for listeners.** A research or diagnostic tool is not shown to listeners as a feature unless it went through a Design.
8. **F8 Use case complete.** Every state of every use case has a feature that carries the listener into it. A state nothing reaches is a missing feature, not a missing screen.

## Running it

```bash
python3 scripts/flow_audit.py                      # every finding, grouped by rule
python3 scripts/flow_audit.py --feature find-the-good-parts   # one feature's scorecard
python3 scripts/flow_audit.py --job "send listening data to my ai"   # every door for a job
python3 scripts/flow_audit.py --json
```

F4 counts every feature that shares a job, controls and recovery screens included, unless it has a `distinct_because`. It exits 1 only when the map is broken (an unknown state, a reference to a missing feature, a missing field).

## Adding or changing a feature

A PR that adds a listener-facing feature, removes one, or changes where it sits adds or edits its record in the same PR, then runs the audit and says in the PR which rules it passes and which findings it adds or clears. A Design names the record it will add (`Design/packet.md`). Read the code for each field and cite it; a field you guessed says "Guess:" in `notes`.

## The first run (2026-12-06, map at `24931373`)

122 features. 23 failures and 45 warnings after calibration. The inventory was built by three background agents reading the code and issues, each record citing `file:line`; the lead merged duplicates, set roles and `distinct_because` reasons, and corrected states it checked by hand. The failures, grouped into one issue per flow rather than one per finding:

1. Your AI as one loop, the owner's research ask (send listening data: three doors and a research log, F3, F4, F7; bring the answer back: four doors, F4, F5; no routine, F8): #5872.
2. The first session (tour ends at Session Export, four ways to learn, expert tools on the new listener's path, F2, F3, F4): #5873.
3. Getting Margins into notes (eight doors, F4): #5874.
4. Hearing less of a show (four doors, F4): #5875, merged into one Hear less door.
5. A copied link (six in-app doors with different results, F4): #5876.
6. Margins from Siri and Shortcuts (three actions, F4): #5877.

Not filed, with why: "find and hear my Margins again" has four doors, but two of them (Skip to your Margins and Next Margin) are the owner's #5717 design and need a look, not a merge; "fix a Margin" has three tools (manage, tidy, move) for different mistakes; the book club feeds nothing else, but it is behind a build flag and not on TestFlight; the F2w and F4w warnings are listed by the script for the next design pass in each area. Two things it can't see: what a screen looks like (that is the visual critic's job) and whether a feature works (that is the real-use proof's).
