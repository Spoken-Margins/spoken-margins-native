# Link list file (`spoken-margins.link-list.v1`)

A listener, or their own assistant, can save one JSON file that lists links. In **+ > Files**, picking the file, or a folder that holds it, makes the app add each podcast episode, article or PDF as if the link had been pasted, in file order. Nothing starts playing.

The app knows a link list only by its `schemaVersion`. A `.txt`, `.md` or `.markdown` file is never read as one, even if it holds nothing but a URL. JSON with any other `schemaVersion` (a Listening Edition, for one) goes the way it always did. Code: `LinkListFile` in SessionKit (#3767).

## Example an assistant can copy

```json
{
  "schemaVersion": "spoken-margins.link-list.v1",
  "title": "Morning brief, November 8",
  "entries": [
    { "url": "https://example.com/article", "title": "Optional display title" },
    { "url": "https://example.com/episode" },
    { "url": "https://example.com/show.xml", "follow": true }
  ]
}
```

## Rules

1. `schemaVersion` must be exactly `spoken-margins.link-list.v1`. A different version of this format (`spoken-margins.link-list.v2`, say) is refused with a message that names it.
2. `entries` is required and holds at least one entry whose `url` starts with `https://` and has a host. Entry order is playing order. One link is a list with one entry.
3. `title` is optional on the list and on each entry. On the list, a title makes the list a Library collection with that name, whichever way it arrives: picked in Files (#3769), found in the Quick Folder, or pasted (#4683). Without a title the links are added as loose items. On an entry it is read but not used: each link is named by the page it resolves to.
4. Unknown fields are ignored, so later versions can add them.
5. A link that is not `https`, or an entry with no `url`, is skipped and named; the other entries still arrive. A list with no usable link is refused.
6. A link listed twice in one file is added once, at its first place. That includes an entry and a `"follow": true` entry with the same link: the first one wins.
7. One file holds at most 50 entries and is at most 1 MB. A bigger file is refused whole, so a long list never half arrives.
8. A link the app can't resolve is named after the list is read, and the other entries still arrive.
9. An entry with `"follow": true` is a show the assistant suggests the listener follow, not an item to add (#4683). Only the JSON value `true` counts: `"true"`, `1`, `false` and a missing field mean an ordinary entry. A list whose only usable entries are follows is accepted. More than 10 usable follow entries (after skipping the ones that aren't `https`) refuses the whole list: "This list suggests more than 10 shows to follow. Ask for 10 or fewer."
10. `followList` on the list (#5474) is the name of a Following collection for the list's `"follow": true` entries. Only a JSON string counts. It is cleaned as any collection name from outside the app (`FollowListName.importedName`): commas become spaces, characters that show nothing are dropped, whitespace is cleaned, and it is cut to 40 characters. Empty after cleaning, a non-string, or a list with no follow entries means no name, and the follows are ordinary suggestions. With a name, an entry's `title` is the show's name in the preview until the show is followed. The 10-follow limit is unchanged. An older build ignores the field (rule 4) and reads the same follows as suggestions.
11. `why` on an entry (#6467) is one line from the assistant on why it chose that entry and what it argues against or adds to the one before. Only a JSON string counts; newlines and runs of spaces become one space, characters that show nothing are dropped (joiners, direction marks and a flag's tags stay), and it is cut at a word to 160 characters with "…". A follow entry's `why` is ignored. When a titled list arrives as a collection (Paste & go, Choose a File, the Quick Folder, Shortcuts; a picked folder keeps none, whether it holds one list or several, because the collection is the folder's and not the list's), the lines are kept beside the collection, keyed by each entry's link, and shown inside that entry's row, under its title, as "Why: …" (VoiceOver: "Why Claude chose it: …", naming the list's `by`, or "your AI"). A later arrival of the same collection replaces the lines it carries and keeps the others. An untitled list makes no collection, so its lines are not kept. The lines are a record of their own kind (`collection_entry_whys`), which an older build never reads, and they never go into a packet, an export or a share link. An older build ignores the field (rule 4).

In a picked folder, the app reads every `.json` file it finds (up to 4 levels deep, 200 files) and adds the link lists; it recognizes them by `schemaVersion` alone, so the file can have any name. Other `.json` files in the folder go to the Listening Edition import as before.

A `"follow": true` entry is never added as an item, on any route. It waits with the shows the listener's assistant suggested, or, in a list with `followList`, as that named collection on Following; nothing is followed until the listener says so. (A link list inside a picked folder skips its follow entries without suggesting them.)

A build that doesn't know `follow` ignores it and adds the link as if pasted. A link list is not a packet, so that is acceptable.

## Stops (#5475)

A list may carry the passages of a long item worth hearing, as "stops". Every field below is optional, there is no new `schemaVersion`, and a build that doesn't know them reads the list as a plain list.

```json
{
  "schemaVersion": "spoken-margins.link-list.v1",
  "by": "Claude",
  "entries": [
    {
      "url": "https://example.org/rsi-review",
      "title": "How Close Is Recursive Self-Improvement?",
      "stops": [
        { "quote": "The case for a fast takeoff rests almost entirely on one assumption", "note": "The one-paragraph claim the whole review defends" }
      ]
    }
  ]
}
```

1. `by` names who chose the stops, trimmed and cut to 40 characters. Without it the app says "your AI". `madeBy` is `"ai"` (the default) or `"person"`; it is self-declared, and only changes the card's symbol.
2. `stops` is per entry. `quote` is the passage's opening words, copied exactly: at least 24 characters (that works without spaces too, for text with none) and at most 1,000. `note` is one line on why, cut at a word to 200 characters with "…". The first 12 stops are kept. A stop missing either field is dropped and listed as "Not added. It came without its words."; a quote under 24 characters as "Not added. Its words are too few to find."
3. An entry may leave out `url` only when it has `stops` and a `title`: it is for something the listener brought in as a file or as text. Such an entry is never an item to add, and isn't named as skipped. A list holding only such entries is accepted.
4. Each quote is placed with the same resolver packets use (`PortableArticleAnchorResolver`). Case, accents, punctuation and spacing are ignored; the words must come in order (the prompt says so, `AssistantSetupPrompt.quoteMatchingLine`). One exact place places the stop at the passage's start. More than one is "It matches more than one place", none is "Its words aren't in this article"; neither becomes a stop. Nothing is ever placed by guess. `Contracts/tools/quote_check.py` runs the same rule outside the app, and every prompt that asks for stops tells an AI that can run code to check its quotes with it first (#6472); `Contracts/fixtures/quote-check/cases.json` keeps the two from drifting apart.
5. An entry finds its item by its link (the canonical-URL match the link import uses), or, without a link, by its title (NFC, case-folded, whitespace collapsed) when exactly one Library item has it.
6. Stops are stored as a silent stop set on the item, one per item and contributor (`StopLayerPlan`, SessionKitSharing): no new table, column or packet field. The same set twice is one set. A set from the same contributor replaces the older one on the Find the good parts sheet; on a list's arrival, an older live set is kept and the new one skipped, unless the new one holds decisions (#6345): a new round of questions replaces the last set from the same contributor, which is removed (and can be restored) once the new one is in. A stop set is never sent in a packet, an export or a share link, and a plain stop is never offered a reply. A quote link's kept notes (#6376) are their own set beside it: a list from the same contributor neither replaces them nor is skipped because of them.
7. On the Find the good parts sheet the reply is previewed before anything is stored. On every other route the list arrives as usual, then each entry's stops go on that entry's item, waiting for the item's text when it isn't on the phone yet (placed when it comes in, or at the next launch). A list with one untitled entry with stops is a reply for one item that came the long way, and opens the sheet's Preview for its item.
8. Research fields (#5872). A stop may carry `heard` (`true` when the listener has heard that passage already; the card shows "Heard before" and the stop is kept but marked), `at` (a podcast time guess: seconds as a number, or `"s"`, `"m:ss"` or `"h:mm:ss"`; negative or over 24 hours is ignored) and `chapter` (the episode's chapter title, cut to 120 characters). A build that doesn't know them ignores them.
9. Podcast stops are the one exception to rule 4's "never by guess". On an episode with a timed transcript the quote is found in the transcript and placed at that time; otherwise at `at` (clamped to the episode's length), otherwise at the start of the one chapter whose title matches `chapter`; otherwise it isn't placed ("Its words aren't in this article"). Every podcast stop is told as "About here" and stored as approximate (`mapInterpolated` or `timestampFallback`), never as exact. A sharper matcher (#6376) may move a stop later; it never makes one exact. When the listener goes to such a stop in the app (#6505), the phone listens for its quote in their copy, as a quote link does (Speech Recognition already allowed, not in Low Data Mode), and keeps the time it heard for next time. Nothing is listened for at import or in the background, and the player does not jump.

10. `end` (#6468): a stop with `"end": true` marks where the useful part of its source ends: from its quote on, the rest repeats what the listener has heard (or another entry), and its `note` says what it repeats. It is placed like any stop (rule 4, or rule 9 for a podcast) and stored as a stop of the set (`end-stop-N`, no new column). It is not a place to go to: Play the Stops, Next Stop, Skim and the trail's count ("Stop 5 of 23") pass over it. When play reaches it, its card rises like any stop's, says "Good part ends here", and offers **Skip the Rest** (the next source's first stop) or **Skip to Next Stop** (a later stop in the same source); with nothing ahead it offers nothing and the source plays on. Nothing skips by itself (Cole, 2026-12-07). Only a JSON `true` counts, and it wins over `heard`. The research prompt asks for it only where the rest of a source really repeats. A build that doesn't know it reads it as an ordinary stop.
11. `readAloud` (#6476) is the listener's choice, told to their AI, of how the list's stops sound when playback reaches them: `true` reads each stop's note aloud there, `false` only shows it, with the tone and its card. It applies to every stop set the list makes, as that set's starting Autoplay (`.guided` or `.companion`, the values the Autoplay menu writes), and the listener can change it later on the Margins tab. Only a JSON `true` or `false` counts; anything else, or no `readAloud`, leaves the set following the item's Autoplay, as before. The Find the good parts prompt has the AI ask it as one of its questions; the daily brief's prompt adds it only when the listener already said. The Preview says it above Add ("Claude's notes are read aloud when you reach them."). Bringing back a removed set with Add takes the new reply's choice when it has one. The same set pasted again while it is still on is "Already added", and keeps its Autoplay: `readAloud` is not part of the set's digest, so it never makes a second set.

A quote link (`https://spokenmargins.com/q#episode=…&quote=…&note=…`, #6376) is a short spelling of a one-entry list with stops for a podcast episode, placed by listening to the listener's copy instead of by text: its format and matching rule are [docs/quote-links.md](quote-links.md).

## Decisions (#6345)

A stop may also ask the listener something. Add a `decision` object to the stop; its `note` is the question:

```json
{ "quote": "We can ship Friday with the old screenshots, or hold a week",
  "note": "Ship Friday, or wait a week?",
  "decision": { "id": "ship-date", "options": ["Ship Friday", "Wait a week"], "default": "Wait a week" } }
```

1. `id` names the question in the answers that come back: letters, digits, `-`, `_` and `.`, at most 40 characters. A missing, bad or repeated id (ids that differ only in case are the same id; `true` and `false` are no id) falls back to the stop's number as text, such as `"2"`; if an earlier stop already named that, `"2-2"`, then `"2-3"`, so no two questions share an id. `options` are zero, or two to four short choices (at most 40 characters each; a longer one is left out, never cut); any other count keeps the question with no choices. `default` is the choice that stands if the listener says nothing: one of the options kept, or else it is ignored and the question stays open. A `decision` that isn't an object leaves a plain stop. An end mark (`"end": true`, rule 10) asks nothing: its `decision` is ignored, and its number is not taken as an id. A set marked `"madeBy": "person"` asks nothing: its decisions are read as plain stops.
2. Only these keys are new. A build that predates them reads the stop as a plain stop, with the question as its note.
3. When the listener reaches a decision, the card says who asks and shows the choices, the default first. Reading aloud says the question, the choices and what happens with no answer. A Margin started while the question is on the card, or in the 20 seconds after it was read, answers it; a tap on a choice saves those words as a written answer, and the card stays 5 seconds with "✓ Answered: …" and Undo, which deletes that answer. The answer is the listener's own Margin, linked to the question under the stored key `stopAnswer` (never `replyTo`), so it never goes into a packet or an export.
4. Reached means the card showed, the question was read, Skim landed on it, or it was answered. A reached decision with a default and no answer is `default_taken`; with no default it is `open`; one never reached is `not_reached`.
5. A decision whose options are exactly `Agree`, `Disagree` and `Question`, with no `default`, is a point to check (#6854). The tapped answer also keeps the stance and the source's words on the listener's Margin, the item offers "Check N points" without listening, and a Disagree or Question with no words is asked about again under "What did you mean?".
6. Send answers, on the set's Manage sheet, gives the share sheet one text: a sentence per question, then a JSON block (`spoken-margins.decision-answers.v1`, [schema](../Contracts/schemas/decision-answers.schema.json)) with every decision's `id` and one `state`, the answers in order, oldest first. Nothing else of the listening goes: no times, places or other Margins. A set the assistant re-sends keeps the answers to questions that kept their `id`.

## Pasted text

A listener can paste the whole reply from their own assistant, which is prose around one JSON block (`LinkListText` in SessionKit, #4683). The app reads pasted text as a link list only when it holds the marker `spoken-margins.link-list.` (case-sensitive). Text without the marker is never a list. Its one refusal is in item 8: a JSON list that lost its marker.

1. The block can be bare, in a ```` ```json ```` fence or in a bare fence, with prose before and after, CRLF line endings or a byte order mark.
2. The app tries each `{ ... }` object that holds the marker, outermost and earliest first, up to 16 of them. The first link list wins; a later object, even one that is refused, never beats it. Another format's object before the list is skipped.
3. With no list, the first refusal is shown (a newer version, too many links or follows, no usable link). If an object holds the marker but isn't valid JSON, or the reply is cut off inside the object (the marker is in a JSON string and the object never closes): "Your AI's reply has a link list that couldn't be read. Ask it for the JSON block again."
4. The marker in prose only, with no object around it, is not a list.
5. The same limits apply as to a file: at most 50 entries, and a reply over 1 MB (1,000,000 UTF-8 bytes) that holds the marker is refused with the size message. Without the marker it is not a list.
6. The Add sheet's paste-or-type bar reads a pasted list before it looks at links, so a friend's share link inside a brief doesn't take over. The sheet closes when the list has arrived; a refusal shows above the bar's field. Text that holds the marker but no list goes the way pasted text always did: the bar adds it as a text item.
7. The prompt the app gives the listener to copy into their AI holds the marker and an example list. If the listener pastes the prompt itself, the bar and the Library card say so and add nothing (`AssistantSetupPrompt.isPrompt`).
8. No marker, but a JSON object with an `entries` array (bare, in a fence, with CRLF or a byte order mark, with prose around it): refused on every paste surface with "Your AI's list is missing its format line. Ask it for the JSON block again, in the format from the prompt." Nothing is added, and it is never guessed into a list: the marker decides (#5472, `LinkListText.looksLikeUnmarkedList`). Only a cheap check for `"entries"` runs on the main thread; the parse runs off it. `entries` that isn't an array, a top-level array, text over 1 MB and prose that only mentions "entries" are not refused this way; in the bar they go the way pasted text always did.
9. Three surfaces read a pasted reply, through one function (`ClipboardLinkOffer.pasteResult(for:surface:)`, #5472): the Add sheet's paste-or-type bar (`.bar`) and the Library's "Add copied link" card (`.card`), which share one decision table and one result (#5876). The bar takes a list, a link, typed text or copied text, and adds copied text as a text item; the card takes a list or a single link and never adds text (it still shows only when iOS's link check fires, #1379); and Settings › Your AI's "Paste your AI's reply", which takes lists only. While a reply is expected (24 hours after a job's Copy brief or Share, ended by any arrival), the card reads "Your AI's reply" and has no auto-dismiss timer. Your AI's **Choose a file** reads a chosen `.json` file by the file rules above.

## Arrival

Every route (Quick Folder, the Add sheet's bar, the Library card, Your AI's Paste row and Choose a File…, the handoff folder) runs one arrival (`LinkListArrivalPlan`, #4683):

1. One arrival at a time. If another import is running, a Quick Folder list stays where it is and the tap says the app is busy; so does the bar.
2. Offline, nothing is tried and no try is counted. The Quick Folder list stays; the bar asks the listener to paste it again online.
3. The key is `linklist:` plus the SHA-256 of the title and the entries' links in file order, so the same list by two routes, or twice, is one collection, and the second arrival adds only what failed before. A file saved under the same name each day with new links is a new collection.
4. A titled list is a collection; an untitled one is loose items. Nothing starts playing and the play queue is not changed.
5. The banner is the collection's usual line, with an Undo when the arrival made items (for a titled list, when it made the collection). Undo moves only the items the arrival made to Recently Deleted, never an item that was already in the Library or the one now playing, then removes the collection and that list's suggestions. It is refused while a Margin is recording.
6. Every attempted arrival, a failure included, is saved as Your AI's "Last list" with its banner line (`LinkListArrivalRecord.summary`, #5472).
7. A list with `followList` (#5474): its follow entries wait as one named collection (`AIFollowLists`, at most 5 waiting; the same key or name replaces the one waiting), and the key gains the line `followList:<name>` after the last link (lists without one hash as before). Pasted in the foreground with follows only (the Add sheet's bar, the Library card, Your AI's Paste row, Your AI's New shows), its follow preview opens at once and no banner shows. From the Quick Folder, Shortcuts or the handoff folder, the banner reads "Your AI made a collection: “Space news”, 6 shows. It's waiting in Following." with **Review**. With items too, the items' banner says the collection is waiting, and its Undo takes the collection back. The preview names the collection first, merges into the listener's own collection of that name (never one that came from a web address, which gets "(2)"), and the collection leaves Following once a show is followed or it is saved; if every follow failed, it keeps waiting.

## Quick Folder

A link list saved in the Quick Folder shows in the Quick Add list like any other file, and adding it adds its links. The scan offers a `.json` file there only when the file itself says it is a link list (the same `schemaVersion` rule, read off the main thread); a Listening Edition or any other `.json` file never shows. A list the app refuses (a newer version, say) does show, so tapping it names the reason. The scan reads at most 40 `.json` files newest first, each at most 1 MB; a bigger file is read only as far as its first 512 bytes and shows only if it announces the link-list format, so adding it can say why it is refused.

New files in the Quick Folder, link lists included, wait on Following until you add them (#4274). A list that didn't fully land stays in the Quick Add list for another tap.

## Shortcuts: Add Link List to Spoken Margins

The listener's own automation (for example one that gets a list from their AI at 6:00) can run **Add Link List to Spoken Margins** with a file or text (#4683). The action runs without opening the app: `LinkListShortcutAction` checks the list (the same recognition as a file or a pasted reply, so text may be a whole reply) and saves it in `LinkListHandoffs/` in the App Group, then says "Saved “«title»” with «n» links. Open Spoken Margins to add them." It refuses what a file or paste would refuse, with the same messages, and says "Give this action a link list file or text." when it gets neither. At most 20 lists wait (the 21st is refused with "Spoken Margins already has 20 lists waiting. Open the app to add them first."), each at most 1 MB, written readable after the first unlock so a locked phone still saves.

The app adds the waiting lists once the share drain has finished its pass, at launch and whenever it comes forward (`drainLinkListHandoffs()`): oldest first, one arrival at a time, through the same arrival as every other route. It stops at the first closed gate or when the phone is offline, and nothing is tried or counted then. A list whose links all landed is removed. One that failed while online is counted (`linkListHandoffTriesV1`), is tried at most once per foreground (a share, a Retry or the network's return can't spend its tries), and is removed on its third failed try, the arrival's banner being the last word. Unreadable files are told once, after the drain. A file that can't be read is removed at once with "A saved link list couldn't be read, so nothing was added from it."

Not yet: a list becoming a Library folder (#3769).
