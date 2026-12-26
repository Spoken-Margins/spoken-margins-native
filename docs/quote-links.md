# Quote links

A quote link opens a podcast episode at a passage an AI quoted, with up to five short notes (#6376). The listener's AI writes it; the listener taps it. The app finds the quote by listening to a minute or so of the listener's own copy; the web listener asks the server to do the same listening for it. This page is the format and the matching rule. The app (`QuoteLink`, `QuoteHeardMatch`, `QuoteSearchPlan` in SessionKit), the server (`research/B4/server/internal/quote`) and the web (`Web/src/app/logic/quote-link.ts`) follow it, and `Contracts/fixtures/quote-link/` holds the test table all of them read.

## The link

```
https://spokenmargins.com/q#episode=https%3A%2F%2Fpodcasts.apple.com%2Fus%2Fpodcast%2Fx%2Fid1%3Fi%3D2&at=23:10&quote=the+case+for+a+fast+takeoff+rests+almost+entirely+on+one+assumption&note=The+claim+the+whole+episode+defends&by=Claude
```

Everything after `#` stays on the listener's device: a browser never sends it to a server. Fields are `application/x-www-form-urlencoded` (`+` and `%20` are spaces). The first value of a repeated key wins, and unknown keys are ignored.

| Key | Meaning | Rule |
|---|---|---|
| `episode` | the episode | required; an `https` address with a host: an Apple Podcasts episode link, the episode's page, or its audio file |
| `at` | the AI's guess at where the quote starts | seconds (`1390`, `1390.5`) or a clock (`23:10`, `1:02:03`), at most 24 hours |
| `quote` | the passage's opening words, as said | 10 to 40 words; outside that the quote is not used and the stop opens at `at` ("about here") |
| `note` | one line on why it's worth hearing | cut at a word to 140 characters; web addresses in it are shown as text, never as links |
| `by` | who wrote it | at most 40 characters; shown as "says it's from" |
| `at2`…`at5`, `quote2`…`quote5`, `note2`…`note5` | stops 2 to 5 | the same rules; a sixth stop is ignored |

A link longer than 2,000 characters as written on `spokenmargins.com` (`https://spokenmargins.com/q#` and its `#` part, whichever host it arrives on), or whose `episode` is missing or not `https`, is refused whole: nothing opens and the listener sees why. A stop with neither a quote nor a note is dropped. The first stop is where the episode opens; the others are notes the listener meets as the episode reaches them.

A quote link is a short spelling of a one-entry link list with stops (`docs/link-list-format.md`): `QuoteLink.linkListJSON()` writes the same thing as a link list, `entries[0].url` = `episode`, one stop per numbered stop with `quote`, `note` and `at`.

Both addresses are plain files, so a quote link needs no web server rule (#7025). `spokenmargins.com/q` is `Site/q/`, whose script goes on to `https://app.spokenmargins.com/q/` with the `#` part. That address is `q/index.html`, the app's own page, which `research/B4/deploy/deploy-web.sh` writes into each web build.

## Finding the quote in audio

Both the app and the server turn heard words into tokens the same way, then look for the quote in order.

**Tokens.** Apostrophes are removed inside words (`don't` → `dont`, curly or straight). The text is folded (case, accents, width), `%` reads `percent` and `&` reads `and`, and it is split on anything that is not a letter or a digit. A number written in digits becomes words: up to 999,999 as said (`120` → `one hundred twenty`), and a four-digit number from 1100 to 1999 or 2010 to 2099 as a year (`1999` → `nineteen ninety nine`, `2024` → `twenty twenty four`; 2000 to 2009 read `two thousand`, `two thousand five`). Longer numbers are spelled digit by digit. A number with thousands commas is one number and never a year (`1,000` → `one thousand`, `12,500` → `twelve thousand five hundred`), and a decimal point reads `point` with the digits after it one by one (`3.5` → `three point five`), when no letter or digit touches the number. The words `and`, `uh`, `um`, `er` and `ah` are dropped, because transcribers add and drop them.

**Words that match.** Two tokens match when they are equal; when both have at least 4 letters and differ by one edit (two edits at 8 letters or more); or when one starts with the other and the shorter has at least 5 letters (`assumption` / `assumptions`).

**A place.** For every token of the heard words, the quote is aligned in order against the next `n + max(3, n/4)` heard tokens (`n` is the quote's token count) by longest common subsequence (of equally long ones, each word takes its latest heard place), starting only on a heard token that matches one of the quote's first three. Leading runs of fewer than three matched words, cut off from the next match by more than one extra heard word, are dropped (an earlier "for a" is not where the quote starts). A place is a candidate when it matches at least two thirds of the quote's tokens and at least two thirds of its content words (tokens of 4 letters or more that are not in the short stop list in the code). Its start is the time of the first matched heard token, moved back 300 ms for each quote token before the first one that matched, never before the heard words' start. Candidates within 10 s of each other are one place, keeping the best.

**The answer.** No candidate: not heard. One place, or a best place whose score beats every other place's by more than 0.1: found, at its start. Otherwise ("a quote said twice", a cold open that repeats a line): ambiguous, and the link opens at the guess, "about here". A quote of fewer than 6 tokens is never looked for.

## How far to listen

The first estimate is the quote's place in a timed transcript the item already has (published, from its page, or transcribed earlier), else `at`, else the start. Listening starts 15 s before the estimate and runs in 30 s windows: two windows first (one minute), then one window after, one before, and so on, until the quote is found or the reach runs out. The reach is 10 minutes either side on Wi-Fi, 3 minutes on cellular, and none on Low Data Mode, which keeps a 128 kbps episode under the 24 MB per-item read budget that landmark placement uses (`docs/landmark-fingerprint.md`). If the listener taps Play before the quote is found, listening stops and the episode plays from the estimate, "about here": nothing jumps once they are listening.

## Not found

The episode opens at the estimate, and the card says "About here. I couldn't hear these words." with the quote shown. This is the one place a stop is placed by a guess, because the listener tapped to go there.

## In the app and for AIs

The app opens a quote link only in a build with `SM_QUOTE_LINKS` (on in Debug, off in Release until the lawyer answers on public links); any other build hands the link to the web listener (`https://app.spokenmargins.com/q`, the fragment kept). `Gate1AppModel+QuoteLink.swift` opens the episode paused at the estimate, `QuoteLinkFinder` listens, `QuoteLinkCard` shows the card (its words are `QuoteLinkCardState`), and Keep stores the notes as an AI stop layer (`QuoteLinkStops`), which no packet, export or share link carries. The public page for AIs is `Site/ai/quote-links/`, and the setup prompt teaches the format in a build that opens it (`AssistantSetupPrompt.quoteLinkParagraph`).
