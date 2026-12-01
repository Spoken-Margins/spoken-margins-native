# Visual language

What Spoken Margins looks like, so that a design pass draws screens that belong to this app (#3866, 2026-12-01). The mockup kit in [`mockup-kit/`](mockup-kit/) draws in these values, so a mockup is on-theme from its first line. The values come from the code. Where this page and the code differ, the code wins: fix this page.

## The feel

The app is a quiet reading room for listening. It is warm paper and evergreen ink, not a dashboard. Here is what that means on screen:

1. **Content first, controls second.** The thing being heard (its picture, title and the moment) is the biggest thing on screen. Controls float on glass above it, and they are small.
2. **Editorial type.** Screen titles and item titles are serif (New York, `.system(design: .serif)`). Everything else is SF. One serif title per screen, never a serif paragraph.
3. **A Margin is the product's mark.** A Margin is warm cream (`captureBackground`) with an ochre bar. When a screen is about Margins, show one. Don't describe one.
4. **Calm colour.** Most of the screen is `bone`, `panel` and `text`. Evergreen is the one accent. Ochre, plum and coral appear in small amounts, for kinds of thing (a Margin, a friend, a warning), never as decoration.
5. **Pictures over paragraphs.** Owner's direction, 2026-12-01: "consents/disclosures should use graphics and small animations, not text blocks". This applies to every screen. If a sentence explains what a control does, try a picture, a better label or a preview of the result first. A line of footnote text is a last resort.
6. **Value at once.** Owner's direction, 2026-12-01: "deliver value immediately". The first thing a listener sees on a screen is the thing they came for, or the result they will get. It is never an explanation of the screen.

## Colour tokens

From `AppSemanticColorRGB` in `Packages/SessionKit/Sources/SessionKit/ExperienceColorContrast.swift`, and `AppColors` in `Gate1RootView.swift`.

| Token | Light | Dark | Use |
|---|---|---|---|
| `bone` | #F7F2E3 | #141A17 | the screen behind the tabs and most screens (used about 80 times; the Library capture at bea7dcb is #F7F2E3) |
| `background` | #F5F7F0 | #121714 | the root container behind everything (4 uses) |
| `panel` | #FFFFFF | #212924 | cards, grouped lists |
| `text` | #17211C | #EBF2E8 | body text |
| `secondaryText` | #5E6E66 | #A8B8AD | captions, metadata |
| `border` | #D6DECF | #47574C | hairlines (0.5 to 0.75 pt) |
| `evergreen` | #144C36 | #7AD69E | the accent: tint, links, selected |
| `primaryAction` | #145238 | #1F5C3B | the filled primary button, white label |
| `softGreen` | #E8F0E0 | #2E4033 | secondary button, chip |
| `captureBackground` / `captureText` | #FFF0BE / #141A14 | same | a Margin |
| `ochre` / `ochreText` | #C28529 / #8C5400 | #F0B852 | a Margin's bar, attention |
| `plum` | #633D7A | #C79EE0 | friends and shared things |
| `coral` | #B24533 | #FF917A | record, gentle alarm |
| `listeningBackground` / `listeningAccent` | #17392F / #DBED8D | same | the Live Session and listening surfaces |
| `dangerText` / `dangerBackground` | #8C211C / #F5E0DB | #FF8C7A / #572621 | destructive only |

Rules that stand (Design/brief.md, 2026-10-16):

- Blue and orange carry status, never red and green. Colour never carries meaning alone: add a shape, an icon, a label or a position. The owner is red-green colourblind.
- Liquid Glass is for controls only (navigation buttons, the mini-player, the tab bar, sheets' grabbers), never for content.
- Every touch target is at least 44 pt.

## Type

Use the iOS Dynamic Type styles, at default size: Large Title 34, Title 2 22, Title 3 20, Headline 17 semibold, Body 17, Callout 16, Subheadline 15, Footnote 13, Caption 12.

- The screen title is `.largeTitle` serif bold, with an optional eyebrow above it (`ExperienceEditorialHeader`: 12 pt bold caps, tracking 1.15, evergreen).
- Section and item titles are `.title3` serif bold.
- Lists are Headline over Footnote.
- Monospace appears only for raw file previews, and only behind a tap.

## Shape and space

- Corner radii are 18 (panels, `ExperienceSurface`), 14 (grouped lists, large buttons), 12 and 8 (small buttons, as in `PrimaryButtonStyle`), and fully round for glass controls and capsules.
- Side margins are 16 pt. Space between sections is 22 to 28 pt. Inside a row, the padding is 11 pt vertical and 16 pt horizontal.
- One card level only. Never put a card inside a card. A grouped list is already a card.

## Motion

Motion is small, quick and purposeful. Use it to show what changed or what is live, never to decorate.

- **Rise in:** a new item rises 8 pt and fades in over about 0.45 s.
- **Live audio:** a waveform pulses.
- **Moving pictures in consents:** a short loop of what will happen, as in PR #5599.

Everything has a still form under Reduce Motion (`withMotion`, `ReduceMotion.swift`), and the mockup kit turns animation off under `prefers-reduced-motion`.

## The bottom of the screen

The mini-player (about 64 pt) and the tab bar float as glass over the bottom 100 to 170 pt. Anything a listener must reach, such as a screen's main action or the last row of a form, stays above them or is pinned in an action bar above them. A design that puts its main action where the mini-player sits is wrong, even if the code's `.miniPlayerKeepOut()` lets it scroll clear.

## Accepted and rejected

- **Accepted:** the Now Playing redesign ("significantly better", with controls still "too bulky") and the Four tabs structure (`Design/proposals/four-tabs.md`).
- **Rejected:** see [`tried.md`](tried.md). Among them are cluttered whole-app directions, shelves of glanceable icons, and extra buttons for rare cases.
- **A lesson, 2026-12-01:** the #4956 Export Design changed only words. It added a heading and a caption to every control, and nobody looked at the result. The screen doubled in height, and its main action fell below the fold (#5605). Explaining a control in more words is not design. [`board.md`](board.md) keeps this and the owner's other verdicts.
