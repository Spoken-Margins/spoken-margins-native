---
name: file-issue
description: How to file, complete or promote a Spoken Margins GitHub issue so it can join the ready queue - the five headings, the labels, the area and the milestone. Use whenever you file a new issue, fill in an existing one, or consider adding `ready`.
---

# Filing an issue

## Before filing

Search open issues first. On a duplicate, comment there instead of filing. One problem per issue.

## One ask, one issue (2026-12-06)

When the owner asks for something, the issue holds his whole ask, not a piece of it. On 2026-12-06 he found that his ask to talk to an AI about a topic, have it gather primary sources and put Margins on them so he could skim a big review had been filed as three sibling issues (#5474, #5475, #5604), each designed and built alone, and none joined them; and a research log (#483) had become a listener feature with no Design. "One problem per issue" means one listener outcome, not one screen, one area or one step.

1. **Quote his words.** Put the owner's own words in **Evidence**, verbatim with the date, ahead of any paraphrase. An agent's summary of his ask is never the only record of it (#1609, #3658).
2. **The Outcome is the whole flow.** Write it from where the listener starts to where they end up, in his terms. Don't cut it down to what one PR can build: the design pass designs the whole flow (`Design/packet.md`), and the issue is built whole in one PR (2026-11-23).
3. **Split only when the parts are separate outcomes**, each useful to a listener on its own, or for the database or packet change that must ship first. Then name the others under a **Same ask** line in each, and quote the owner's whole ask in each. Use GitHub's native "blocked by" link only where one part truly waits on another (the database or packet change that ships first): a blocked-by link is a hold ("Queue state" below), and it would park a sibling that could be built now.
4. **Before filing, look for the pieces already filed.** Search for open issues that carry part of the same ask. Add to the issue that holds the most of it rather than filing a sibling, and name the others under **Same ask**.
5. **Place it.** Name the use case and the state the listener starts in and ends in, from `Design/user-flow/user-flow.json`, under **Evidence** or **Outcome**. If the job already has a door (`python3 scripts/flow_audit.py --job "<job>"`), say whether the new work replaces it.

An issue is built whole, in one PR, by one thread (Cole, 2026-11-23). Don't write a plan of steps or slices into it that expects several PRs. The only split is two PRs, when a database or packet change must ship before the feature; say so in **Done when** if it applies.

## Body headings

- **Outcome:** one or two sentences on what's different for the listener or the pipeline when it's done.
- **Evidence:** what was seen, with the build number or `main` commit. For a bug: steps, expected, actual, and the real input that failed (the link or file itself, when it isn't private).
- **Done when:** numbered, checkable items, including the test that must fail without the fix. For an issue in a listener-facing area (any area but groundwork), the last item is the real-use proof: "A `**Real-use proof**` of the real link, file or screen, run start to finish, is on the issue or the PR" (docs/workstreams/real-use-proof.md). The issue can't close without it.
- **Must not break:** the journeys ([docs/journeys.md](../../../docs/journeys.md)), packets, the database, and the owner's Library and recordings it could touch.
- **Cost and catch:** required when the work adds or changes a recurring cost (a lane step, a scheduled job, an agent loop, a per-PR check). Its cost per run, how often it runs, what it catches with evidence, and the signal that would show it's waste.

## Labels

- `bug` for failures.
- Exactly one area label from [docs/areas.md](../../../docs/areas.md): `area: get it in`, `area: hear it well`, `area: answer it`, `area: pass it on`, `area: groundwork`, `area: housekeeping`. Flaky tests, speed and pipeline work are `area: groundwork`.
- `ready` only when every heading above is filled in and the issue fits the standing calls. Fill missing headings yourself when the issue honestly supports it.
- `needs-design`, not `ready`, on an issue that changes what a listener sees or hears (a new or changed screen, control, words, sound or flow) and has no **Design** comment yet (#3866; OWNER.md, "Design comes before building"). The design pass (`scripts/design_queue.py`) takes it, posts the Design and swaps the label for `ready`. A bug whose fix only restores what a Design or the shipped app already shows goes straight to `ready`. **An `owner-asked` issue never gets `needs-design` (2026-12-18, sweep rule 21):** it goes to `ready`, and the thread that takes it runs the design pass itself before building. Twice the separate design pass stopped running and his asks waited for days (#6026, #5838); the sweep moves any owner ask it finds in `needs-design`.
- `where:mac` only when it needs Mac hardware, signed-in Mac accounts or a physical device, not merely an iOS build. One more case (owner, 2026-11-23): an issue that changes what a listener sees or taps on an app screen in the sharing flow, so a session that can see it builds it (`AGENTS.md`, "A sharing change to an app screen").
- `owner-asked` when the owner asked for it himself.
- `priority`: add it when the owner has called the issue his top priority (owner, 2026-11-22: "yes", agents may set it then), quoting his words on the issue. Otherwise never add it, and never remove it; only the owner or the lead session does.
- An outsider's issue (not OWNER, MEMBER or COLLABORATOR) gets `needs-triage-review` and a short reply, never `ready`.

## An approved design gets its own issue the same day (2026-12-02, #5696)

When the owner approves a design or a prototype (in the chat, on a design board or on a tracker), the session that hears it files the issue that builds it that day: the five headings, the area it changes (never `area: groundwork`, so it closes only with a real-use proof), `ready` and the Design (or a link to it) in its body. Never leave the build hanging off a `tracker`: threads claim issues, and nothing claims a tracker's sub-work. Prototype v3 of the Margins tab was approved on 2026-11-17 under tracker #3216, built as drafts that named only the tracker, and sat ten days until #5658 was filed. `scripts/sm_sweep.py` rule 19 flags a Design comment posted on a tracker, and rule 16 files an issue for a stalled PR that names no open issue of its own.

## Queue state: every open issue has exactly one (2026-12-01)

An open issue is `ready`, `in-progress`, `needs-owner`, `needs-design`, `deferred`, `agent-verify`, `validate-by-use`, `tracker`, in the Later milestone, or **blocked by an open issue through GitHub's native "blocked by" link**. Anything else is invisible to every thread: #4709 and #5474 sat nine days with `ready` left off and a comment saying "needs #4672's sheet", which no script reads. `scripts/sm_sweep.py` rule 17 lists every issue with none of these, loudly.

- **A hold is a link, never a sentence.** To say "this waits on #B": `gh api -X POST repos/Spoken-Margins/spoken-margins-native/issues/N/dependencies/blocked_by -F issue_id=$(gh api repos/Spoken-Margins/spoken-margins-native/issues/B --jq .id)` (REST works from a cloud session). The `.id` is the issue's numeric id, not its number. Write the reason in a comment too, for people; the link is what the sweep reads. The link needs an issue, not a PR: if the wait is for code, link the issue that PR is for.
- **When the last blocker is done the sweep moves the issue** (rule 18, with `--apply`): to `ready`, or to `needs-design` when its newest Design comment is older than the work it waited on, so a design written before that work isn't built unseen. A blocker is done when it is closed, or open with a validation label and a merged `Closes`/`Part of` PR.
- Never leave an issue with no state because "it's not ready yet". Give it its real one.

## Milestone

A milestone is a release named by app version (`0.2`, hotfix `0.2.1`) and holds only what blocks that release reaching testers. When unsure, leave it empty. `0.2` (Showcase) is cut to #2256, #2096, #2505, #2511, #2717, #3633; nothing else joins it unless it blocks the tester build, and never move issues back into it. Groundwork has no milestone unless it blocks a release; then it goes in that release and keeps `area: groundwork`.

A bug that would stop the owner using the build goes to him as a one-line question, through the [ask-cole skill](../ask-cole/SKILL.md).
