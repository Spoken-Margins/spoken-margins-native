# Design board

The owner's verdicts on what the design pass has made: what failed and why, and what was good (#5618). Every design pass reads it before designing. The visual critic and the gap finder check each new Design against every principle below, and they report any match as a gap. Pictures are in [`board/`](board/), from test simulators and fixtures only.

Add an entry only when the owner gives a verdict, and quote his words and the date. A reviewer's reasons may support an entry, but they are labelled as the reviewer's. Newest entries go at the bottom of each section.

The owner, 2026-12-01: "We need a board of shame for the designer. The settings screen should go there. The quiz should go there, and the export screen should go there. I'm actually thinking that a board of goodness would be easier, because I've yet to actually have a good design that the Opus design agent has provided."

## Bad

### 1. Export screen: explained, never looked at

- **Issue and Design:** #4956, [Design comment](https://github.com/Spoken-Margins/spoken-margins-native/issues/4956#issuecomment-7123784616) (Mac design worker, Opus, 2026-11-24). Built in #5273.
- **Before and after:**
  - [before](board/export-1-before-4956.jpg) (test simulator, bea7dcb)
  - [after](board/export-2-after-4956-redrawn.jpg) (redrawn with fixture names from the owner's phone, 2026-12-01)
- **Owner's verdict:**
  - #5605, 2026-12-01: the page is "filled with unnecessary text that pushes useful buttons and actions below the screen".
  - "Copy and export could be in line with one another, and at the very least, they should be above the bottom of the page and also above where you'd expect the playback pill to be."
  - 2026-12-01: one of the three entries on this board.
- **What went wrong:**
  - The issue said the labels were jargon. The Design kept every control and changed only the words.
  - It added a heading over each picker, a caption under each choice and a caption under each toggle.
  - It never saw the screen. Its own words: "the layout below is taken from the code".
  - All 14 of its Defaults taken were about wording or code, and none was about layout.
  - The screen roughly doubled in height, and Export Session fell below the fold, under the playback pill.
  - Two controls set the same thing: the Contents picker and the Margins and AI toggles. The Design wrote a caption to explain the clash instead of removing it.
  - A fresh designer's view, 2026-12-01: "an engineering and copy spec, not a design spec".
- **Principles:**
  1. Look at the screen before and after. A design drawn from code is not a design.
  2. Words are not the fix for confusing controls. Cut, merge or relabel first. Add a caption last.
  3. The main action is on the first screen, above the playback pill.
  4. Two controls that set one thing are a design flaw to remove, not to explain.

### 2. Settings: explanations hidden behind ⓘ, and the structure left alone

- **Issue and Design:** #5339, [Design comment](https://github.com/Spoken-Margins/spoken-margins-native/issues/5339#issuecomment-7260290000) (cloud design thread, 2026-11-29). Built in #5528.
- **Before and after:**
  - [before](board/settings-1-before-5339.jpg) (test simulator, bea7dcb)
  - [after](board/settings-2-after-5339.jpg) (test simulator, 2026-11-30, after #5528)
- **Owner's verdict:**
  - 2026-12-01: "Our settings screen is a complete disaster" (#5609).
  - His named problems:
    - "Where your Margins go" names no folder.
    - The only folder shown is an import folder, and nothing says which way is in and which is out.
    - The export folder sits in a separate "Notes Folder" section under another name.
    - "Import Inbox ⚠ 7 failed" gives no reason until a tap.
- **What went wrong:**
  - The issue asked to move explanations behind ⓘ, and the Design did exactly that for 10 rows. It treated the request as the design.
  - It left one `Form` of about 45 rows in 8 sections, with four disclosure groups.
  - It kept "Import & Export" mixing export, import folders, the failure inbox, Your AI, Listening Edition, Zotero and Read Later.
  - It added a new ⓘ control to many rows, which is more chrome on a screen that was already crowded.
  - It never asked what a listener comes to Settings to do, or whether the sections were the right ones.
  - The after picture shows "Notes Folder: Choose Notes Folder" and, just below it, "Where your Margins go: Not chosen", with nothing tying the two together.
- **Principles:**
  1. An issue's "Desired behaviour" is a challenge, not a layout. Solve the listener's problem behind it.
  2. When a screen is a junk drawer, fix the structure: what the groups are, and what sits on the top level. Rearranging the words inside it is not enough.
  3. One concept gets one name in one place. Here that is where Margins go out, and where files come in.
  4. A status shows its reason where it is shown, such as "7 failed, because …", not behind a tap.

### 3. The podcast-finding quiz: one of three versions, built as the product

- **Issue and Design:**
  - #4674, [umbrella Design](https://github.com/Spoken-Margins/spoken-margins-native/issues/4674#issuecomment-7083979198) (2026-11-22)
  - #4707, [page Design](https://github.com/Spoken-Margins/spoken-margins-native/issues/4707#issuecomment-7086652568) (Opus high, 2026-11-22)
  - Built in #5046 and #5053. The page is `Site/quiz/`.
- **Screens:** [first screen](board/quiz-1-first-screen.jpg) and [whole page](board/quiz-2-whole-page.jpg) (headless browser, 390 pt wide, the page's own question data; 2,670 pt tall).
- **Owner's verdict:**
  - 2026-12-01: "The quiz is absolutely terrible."
  - "This fails on so many levels."
  - He asked for an Opus review that applies "human factors and best practices from creating surveys or quizzes of these sorts".
  - His own reasons are not recorded yet. They will be added to #4674 and here.
- **What went wrong** (the 2026-12-01 Opus survey-design review on #4674; the reviewer's reasons, not yet confirmed by him):
  - He asked to try three versions before choosing: a listening quiz, a hybrid, and taps and text. Only taps and text was built, and the Design called it the version "for repeat use".
  - His pair question, "What do the two of you disagree about?", was cut.
  - Questions are hard to answer about someone else ("What do they bring up at dinner?"), and some use jargon from the dry run ("How hard should it push?" with no examples).
  - The phone format is wrong: one long scroll of 8 questions, 4 text boxes, and no progress.
  - The payoff is homework. The listener copies a prompt, opens another app, and pastes the answer back. The page never shows an episode.
  - It doesn't feel like a quiz: it never reacts to answers, and one typed word is enough to make a prompt.
- **Principles:**
  1. When the owner asks to try several versions, design and show all of them. Never quietly build one as the product.
  2. Never cut a question, control or step the owner named, unless he says yes first.
  3. A form on a phone is one question at a time, with progress showing. Taps beat typing, and every choice has an example.
  4. The payoff comes on the page: show the result, not instructions for getting it elsewhere.
  5. "It works" (the page loads, Copy works) is not "it's good". Show the owner the design before it is built.

## Good

None yet. The owner, 2026-12-01: "I've yet to actually have a good design that the Opus design agent has provided." An entry goes here only when he names a design as good, in his words.

For contrast, the two redesigns the owner has accepted came from earlier rounds, not from this pass. [`tried.md`](tried.md) lists them: Now Playing ("significantly better") and the Four tabs structure ("Great work! Four tabs works").
