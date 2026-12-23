---
name: triage
description: The Spoken Margins coordinator's daily triage - sort new issues, set areas, complete and promote issues, route merged listener-facing fixes, and sweep orphans. Use only in the daily triage scheduled task (21:30 Eastern) or when the coordinator is asked to run triage by hand.
---

# Daily triage

Runs at 21:30 Eastern as a scheduled task in the project. Don't ask the owner about the routine itself.

1. **New issues:** sort every issue opened since the last triage. Set exactly one area label on each, and complete it per the [file-issue skill](../file-issue/SKILL.md). A listener-facing change with no **Design** comment gets `needs-design`, not `ready` (file-issue skill, "Labels"), except an `owner-asked` one, which gets `ready` and is designed by the thread that builds it (sweep rule 21, 2026-12-18). Comment on duplicates and close them toward the original.
2. **Merged listener-facing fixes:** route each one per the [dispatch skill](../dispatch/SKILL.md), section 2 (`agent-verify`, `validate-by-use` or `status: needs-human-validation`). Leave it open until a `**Real-use proof**` is recorded on it (`scripts/real_use_proof.py --issue N --pr M`); report it as "merged, not yet shown working" until then.
3. **Orphan sweep:** run `python3 scripts/sm_sweep.py` and read its `QUEUELESS` line (rule 17): every open issue with no queue state (none of `ready`, `in-progress`, `needs-owner`, `needs-design`, `deferred`, `agent-verify`, `validate-by-use`, `status: needs-human-validation`, `tracker`, the Later milestone, or a native "blocked by" link to an open issue), plus every `owner-asked` or `found-on-phone` issue older than 3 days with no open PR. Give each one a state: complete and promote it to `ready`, or add its real state. "Why not" is never a one-line comment: a hold is a blocked-by link ([file-issue skill](../file-issue/SKILL.md), "Queue state"), and an issue left with no state is a failed triage. Also read `UNBLOCKED` (rule 18): the sweep's `--apply` moves those, and a `needs-design` it sets is a design re-check, not a mistake. The sweep, not this step alone, is the safety net: it runs on every wake and hourly dispatch.
4. **Milestones:** a milestone holds only what blocks that release. Move anything else out; never move issues back into `0.2`.
5. **Report:** only what needs the owner, through the [ask-cole skill](../ask-cole/SKILL.md). Otherwise post nothing.
