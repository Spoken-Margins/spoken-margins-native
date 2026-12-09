# Design starting packet

Every design session loads this before it designs anything: the design pass (`ops/claude/design-pass-brief.md`), a cloud design thread, and anyone drafting a Design by hand. It exists so a Design places its feature in the listener's journey and in combination with the other features, instead of designing it alone in the scope of its issue (owner, 2026-12-06).

Read it with `Design/user-flow/README.md` (the map and the checklist), `Design/board.md` (the owner's verdicts), `Design/visual-language.md` and `docs/areas.md`.

## Why this exists

Two things the owner found on one day, 2026-12-06.

1. **The listening-signals export.** He tapped Settings › Privacy › Export Listening Signals, gave the file to an outside chatbot, and got back a web page with ticks that "stay in this browser only". Nothing in it could come back into the app. The button was built for research: #483 (2026-09-30) made it so he could feed `research/D3/evaluate.py`, and it never had a Design. Three later Designs each added their own way to send listening data to an AI (Your AI's prompt in #4683, the "Include my listening signals" switch in #5472, Rules' "Send my listening" in #4050) and each said to leave the Settings button "unchanged". So a raw research log sat in Settings looking like a listener feature, with no prompt for the AI, no way back, and three siblings. No Design asked what happens to a listener who starts there.
2. **His research ask.** He asked to talk to an AI about a topic, have it gather primary sources for a long listening queue, and put Margins on them, using what he has already heard, so he could skim to the interesting parts. No issue ever held that whole ask. It was filed as separate pieces: #5474 (a named collection from a conversation), #5475 (stops on one long article) and #5604 (a guided brief whose "Crash course" job makes a collection with no stops). #5475's own Outcome says "using their Listening Signals", and its Design dropped them as a Default taken ("No listening signals in this ask"), along with podcasts ("Text items of 20 minutes or more only"). Each piece passed its own Done when. None of them joins topic, sources, stops and the queue.

The cause is the same in both, and it now happens before any pull request exists. The whole-issue rule (2026-11-23) and the one-session rule (2026-11-26) stopped slicing at build time. The cutting moved earlier: one spoken ask is filed as several single-area issues, and each Design reads one issue and its parent, never its siblings. "Cut before you add" and the "what was cut or merged" line reward a smaller scope, and the cut parts go to follow-ups nobody owns end to end. In the 30 newest Designs (2026-12-03 to 12-05), 21 sent part of the ask to a follow-up, a later issue or "out of scope".

## Before you design: place it

Answer these at the top of `design.md`, before "The job". Each answer cites the map (`Design/user-flow/user-flow.json`), a screen, or an issue. They become the **Where it sits** part of the Design comment.

1. **The owner's ask, whole.** Quote the owner's own words that started this, from the issue, its parent, the chat record or `docs/decisions.md`, not an agent's paraphrase. Then list every issue that carries a piece of the same ask. The design pass is handed them: `scripts/design_context.py` (#5933) lists every issue linked to the batch by `Part of`, a **Same ask** line or a mention, in both directions, designed or built or not, with the map features they touch. Read them all, and search only for what it missed (an ask filed with no link). If the ask is bigger than this issue, you design the whole flow (below, "Design the flow, build the issue").
2. **Use case and stage.** Which use cases (`podcasts`, `articles`, `papers`, `pkm`, `friends`, `book_club`, `your_ai`, `meetings`, `books_elsewhere`) and which stage: new, familiar or expert. Who is not served, and why that's acceptable.
3. **Before.** The state the listener is in, and the screen and feature they were on just before. How did they get here, and what do they expect?
4. **After.** The state it leaves them in, and what they do next. Name the next feature. A feature that leaves them with nowhere to go fails F5.
5. **Output and the way back.** What it produces. If the output leaves the app, name the feature that brings the result back, or say why the job truly ends outside. "The listener can do whatever they like with the file" is not an answer.
6. **Other doors for the same job.** Run `python3 scripts/flow_audit.py --job "<the job>"`. For each other door: merge it, remove it, or say in one line why both should exist. Never leave an older door "unchanged" without that line.
7. **Combinations.** Which existing features can take this one's output, and whose output can it take? Prefer the app's backbones over a new format: a Margin with its lead-in, Skim stops, a Library collection, a link list (`docs/link-list-format.md`), Following, the reply mailbox. Name one combination that makes the whole better than the parts, and put it in the design or in Defaults taken with why not.
8. **What a new listener sees.** Is it on the new listener's path (`new_listener_path` in the map)? If it is useful only later, it waits until the listener reaches the stage that needs it.

Then run `python3 scripts/flow_audit.py --feature <id>` for every feature the Design changes, and write the record for any feature it adds. The Design names which checklist rules it passes and which findings it clears.

## Rules

1. **Design the flow, build the issue.** When the owner's ask spans several issues, design the whole flow once, in one Design. Post the Design on the issues in your batch; on each open sibling outside it, comment a link to that Design and say which part it carries. A sibling that already has a Design, or is already built, keeps it: say in your Design where the two differ, and what the sibling's next pass should change, rather than redesigning it unasked. A part you leave for later names the issue that carries it, and the part you ship still leaves the listener somewhere useful (F5). A Design that only covers its own issue's screen when the ask is bigger is a gap the gap finder reports.
2. **A Default taken never drops a word of the owner's outcome.** Narrowing what he asked for (no listening signals, text only, one item at a time) is a `**Decision for Cole**`, with your recommendation, not a Default taken. Defaults are for taste and technique.
3. **No research or diagnostic tool reaches listeners undesigned (F7).** A file built for us, such as a log, a diagnostics export or a test hook, stays behind a debug build or Diagnostics, or it gets a Design that gives it a listener's job, before or after and a way back.
4. **One door out and one door back per job.** For the AI especially: one way to hand the AI what it needs, and one way for its answer to come back, used by every job.
5. **Outputs come back as things the app already understands.** An AI's answer, a friend's reply or an import lands as a collection, a follow, stops, Margins or an item, never a page the listener reads somewhere else.
6. **Don't teach a new listener an expert job.** The first session is for first sound, first Margin and hearing it back. Exports, rules, AI and meetings appear when the listener reaches them.

## The target flow: research a topic with your AI

The owner's ask (chat, 2026-12-06): "talk to an AI about a subject or topic that I was interested in. Then it would collate a bunch of primary sources and then put margins on them to help me skim to the interesting parts and finish that large amount of primary source review in a short amount of time." Earlier the same day: "for a listening queue that is a 4 to 6 hour of straight content, make it so that I can skip through it using margins as kind of anchor points that the AI provided", "given the fact that I've actually heard a lot of the adjacent context", "based on my listening signals". The issue that builds it is #5872. This is the reference design for every Your AI Design: new Your AI work is placed as a part of this flow or says why it isn't.

### What exists today, and where it breaks

These are facts from the map and the code at `24931373`.

1. **Talking to the AI** happens outside the app, by copy and paste. Your AI has a guided brief (#5604, not built; a Decision for Cole is open on whether copy and paste ships beyond the owner) and New shows' three questions (#5474).
2. **Sources** come back as a link list pasted into the app, which lands as a named collection (#5474, PR #5772). Good.
3. **Stops** come back only through "Find the good parts" (#5475, PR #5785): behind Labs, on one text item of 20 minutes or more at a time, from a separate copy and paste, and with no listening signals in the prompt. Podcasts get none.
4. **What he has heard** goes out through four doors with three formats (Settings' raw export, Your AI's switch, New shows' share, Rules' summary). None feeds the stops prompt.
5. **Skimming the queue**: Skim and Next Margin work inside one item. Nothing plays a collection stop to stop.
6. **After**: his Margins on the queue go nowhere new. Nothing offers the next round.

### Recommended design

One loop, in five steps. Each step reuses a backbone the app already has.

1. **Ask.** On Your AI, the job "Get on top of a topic" (the Crash course tile of #5604). The listener says or types the topic and how long they have. The app sends one handoff that carries the topic, the time budget, and what they have already heard: titles and sources of finished and half-heard items and their Margins' words, summarised on the phone in the #4050 Markdown form, not the raw log. This is the one door out, used by every AI job.
2. **One answer back.** The AI returns one reply holding the sources and, for each, the stops: a quoted passage (or a time for audio), a short reason, and a mark for "new to you" or "you've heard this before, skip". The reply is one file in the link-list format extended with the #5475 stop fields, so the existing paste, Quick Folder, Shortcuts and future relay routes all carry it. This is the one door back.
3. **Lands as a research collection.** One Library collection named for the topic, with every item imported and its stops attached as an AI layer of written Margins. The row says what ▶ starts (#5584): "Research: chip export controls · 23 sources · 5 h 40 m · about 1 h 50 m at the stops".
4. **Listen at the stops.** ▶ on the collection plays stop to stop across items: each stop's lead-in and passage, then the next stop, with Skip and "keep listening here" to drop into the full source. Articles and PDFs anchor by quote. Podcasts anchor by a transcript where one exists (a publisher transcript, or on-device transcription after download) and otherwise by chapter time, marked "about here". The listener's own Margins work as everywhere else.
5. **Next round.** When the collection is done, or on demand, "What next?" sends the listener's Margins on the collection back through the same door, and the answer lands as the next round's collection.

Why this one: it is the owner's ask end to end, it adds no new kind of object (collections, link lists, written Margins and Skim already exist), it gives the AI one contract that every route can carry, and it retires three of the four signals doors and three of the four paste doors.

### Weaknesses, and what we would do about each

1. **The AI can't hear a podcast.** Stops on audio need text. Use publisher transcripts first, then on-device transcription of downloaded episodes (it costs battery, so it runs only on the queue, on power), and chapter times as the fallback, labelled approximate.
2. **Copy and paste is still the route today.** The owner called it fine for his own prototype and "degrading" for listeners (#5604, 2026-12-01). Build the loop on the one contract, ship it to the owner behind Labs first, and let #5604's decision and #5107's relay replace only the transport.
3. **Quoted anchors can miss.** #5475 already surfaces anchors it can't place instead of guessing; keep that, and count misses so the prompt can be tuned.
4. **What he has heard is personal.** Summarise it on the phone, show what will be sent as a picture before the first send, and send nothing without the listener's tap.

### Alternatives considered

1. **Keep the three pieces and link them with buttons** (Find the good parts on each item of a collection). Cheaper, but it keeps one copy and paste per item, and a 23-source queue means 23 round trips.
2. **Generate a new spoken summary of each source instead of stops.** Shorter to hear, but it replaces his primary sources with the AI's words, which is the opposite of his ask (#5475 Proposed experience 2: "not a substitute summary").
3. **A built-in AI only (Apple's server model or Claude on the app's credits).** The best experience in the end, but it waits on #5604's decision and on cost; the one contract above lets it slot in later without a redesign.

## A worked check: what the checklist says about the signals export

`python3 scripts/flow_audit.py --feature export-listening-signals` fails F3 (leaves the app with no way back), F4 (three doors for "send listening data to my ai"), F7 (research origin, never designed), and warns on F2w and F6. Any one of those questions, asked in #4683's or #5472's Design, would have caught it.
