# App Store submission answers (DRAFT)

**Status: DRAFT for Cole's review. Nothing here has been entered in App Store Connect, posted or published.** This page drafts the answers #175 needs and checks them against the code on `next` at `70f043f` (2026-09-30). Paths are shortened:

- `A/` is `App/SpokenMarginsApp/Sources/SpokenMarginsApp/`.
- `M` is `A/Gate1AppModel.swift`.
- `SK/` is `Packages/SessionKit/Sources/`.

Re-check the citations if the network code changes before submission.

**Updated 2026-11-18 (#2842, redline A8).** The table below now lists the share-link upload, the podcast name search, Type III Audio, the server-config fetch and the community-map calls, which the first draft called absent or left out. Rows 13 to 17 cite the code by file and symbol, because line numbers drift. **The label answers are not changed here.** Whether encrypted audio and text that the server cannot read count as "collected" is for the lawyer, so redline B6 in `docs/legal/public-wording-redlines-2842.md` waits with the public share-link release.

## 1. App Privacy ("nutrition label")

### Short answer

- **Does the app collect data?** Draft answer: **Yes, one type: "Other User Content", linked to the user, not used for tracking.** The reason is the optional Readwise and Zotero syncs (rows 12 and 19): when a listener turns on "Send Margins to Readwise" or "Send Margins to Zotero", Margin text and the passage around it go from the phone to their own account there. Over-declaring is safe; under-declaring is the compliance risk (owner's walkthrough on #175, 2026-10-17). Whether that sync is "collection" at all is attorney question 7 ([attorney-questions.md](../legal/attorney-questions.md)). Nothing else is collected on the condition in Q1, which is now met: the owner's server keeps no logs that tie an IP address to a request beyond serving it.
- **Tracking:** No. The app has no ad or analytics SDK and never calls App Tracking Transparency, AdServices, `ASIdentifierManager` or `identifierForVendor`. The only packages are onnxruntime 1.24.2 and ZIPFoundation 0.9.21.

### What leaves the device

Apple counts data as "collected" when it leaves the device and the developer or the developer's partners can keep it longer than it takes to answer the request. The app has no account, backend database, analytics or crash SDK. Everything that does leave the device:

| # | When | Where it goes | What goes out | Code |
|---|---|---|---|---|
| 1 | **Every launch, automatically** | `spokenmargins.proximitytoprogress.com/onboarding/v1/manifest.json`, then its tour audio (the owner's server) | Nothing beyond the request itself (IP address) | `M:15623`, `SK/SessionKit/GuidedOnboardingCoordinator.swift:42`, `:64`, `:86`, `:95` |
| 2 | First run: the podcast drawer opens by itself | `spokenmargins.proximitytoprogress.com/onboarding/catalog/v1/` (owner's server), then each show's artwork from the show's own publisher or image host (about 25 hosts, #1732) | Nothing beyond the request | `SK/SessionKit/SourceCatalogStore.swift:32`, `:168-174`; `A/CatalogDrawer.swift:59`, `:232` |
| 3 | Following a show or site (user), then an **automatic refresh** at launch, at most every 6 hours | The feed or site the user followed; `substack.com` for Substack links | The feed URL (a private feed URL can carry a token), plus ETag and If-Modified-Since | `A/FollowedSourceCoordinator.swift:197`, `:292`, `:334`, `:349`; `SK/SessionKitFeeds/SubstackPublicationResolver.swift:119`; `M:15622` |
| 4 | User pastes or shares a podcast link; also when **importing someone else's packet** | `itunes.apple.com/lookup` and `/search`, `open.spotify.com/oembed` and `/embed`, publisher pages and feeds | The pasted link. For a Spotify link, the episode title as a search term | `A/PublicPodcastLinkResolver.swift:402-421`, `:1284`, `:1388`, `:1410`; packet import `M:8208` |
| 5 | After a podcast import that lists transcripts, **automatically** | The publisher's transcript URL | Nothing beyond the request | `M:12196` (scheduled at `M:3277`) |
| 6 | Playback (user), offline download (**automatic on Wi-Fi**, user-only on cellular), and transcribing a short window of a streamed episode's audio after a Margin is recorded (**automatic**) | The episode's audio host | The enclosure URL | `SK/SessionKitAudio/AudioAdapters.swift:1855`, `:3615-3626`; `A/PodcastDownloadCoordinator.swift:453`, `:472`; `SK/SessionKit/PodcastDownloads.swift:153-158` |
| 7 | User adds an article (share, paste, Safari extension handoff, followed article, Read Later) | The article's site, in a hidden non-persistent web view with page scripts and images blocked | The article URL | `A/AppOwnedReadablePageExtractor.swift:53-69` |
| 8 | User shares a PDF link | The PDF's host | The PDF URL | `M:3557` |
| 9 | User connects Readwise Reader or Raindrop.io, and taps Refresh | `readwise.io/api/v3/list/`, `api.raindrop.io/rest/v1/raindrops/0` | The user's own access token. It is kept in the Keychain as `WhenUnlockedThisDeviceOnly` (`A/ReadLaterModel.swift:11-16`, `M:16835`) | `SK/SessionKit/ReadLaterClient.swift:29-36`; `A/ReadLaterModel.swift:33-35` |
| 10 | **Removed (#2845).** The OpenAI client and its settings are no longer in the app, so nothing is sent to `api.openai.com` | — | — | `git grep api.openai.com -- App Packages/SessionKit/Sources` finds nothing |
| 11 | First on-device transcription | Apple's speech-model download (`AssetInventory`) | The locale | `SK/SessionKitAudio/AudioAdapters.swift:226-229` |
| 12 | **Off by default.** The listener turns on "Send Margins to Readwise" in Settings. Then the app checks once a minute while it is open, including Margins that already exist when it is first turned on | `readwise.io/api/v2/highlights/` (Readwise, with the listener's own token; no Spoken Margins server) | For each Margin with text: the Margin text (as the note; for a spoken Margin, its transcribed words), the source passage around it (as the highlight), the item's title, author, a shareable source URL (private feed links are dropped), category and creation time. Recording audio is not sent | `A/ReadwiseHighlightSync.swift:12`, `:33-45`, `:89-114`; `SK/SessionKit/ReadwiseHighlightClient.swift:8-52`, `:79`; toggle text `A/PKMSettingsViews.swift:427-430` |
| 13 | **Share as Link**, in a build with `SM_SHARE_LINK_CREATION` on (internal and beta builds; `project.yml`). Only after the listener agrees in the consent alert, the first time (`ServerSendConsent`, share-links) | `POST /api/v1/links` on the owner's server (`ShareLinkUpload.linksPath`) | The packet and a preview, each sealed on the phone with a key that stays in the link's `#` part and never reaches the server. The packet holds the Margins' audio and text, a source excerpt, the source's title and address and the sender name if typed. The server keeps the sealed copy 30 days and cannot read it | `SK/SessionKit/ShareLinkUpload.swift` (`linksPath`, the seal and upload); `A/ShareLinkSender.swift` (`ServerSendConsent.hasConsented(to: .shareLinks)` guard); `SK/SessionKit/ServerSendConsent.swift` |
| 14 | **Opening the share sheet for a link**, automatically before it needs the server | `GET` of the server config (`BridgeService.refreshConfigOnly`), which says whether links are on | Nothing beyond the request. It carries no library data and no identifier | `A/BridgeService.swift`, called from `A/ShareLinkSender.swift`; `SK/SessionKit/BridgeManifestStore.swift` |
| 15 | **Typing at least 2 letters in the podcast search box** | `itunes.apple.com/search` (Apple's public podcast search) | The typed words as `term`, plus the request itself | `SK/SessionKit/ITunesSearchSourceResolver.swift` (`https://itunes.apple.com/search`); `SK/SessionKit/PodcastNameSearch.swift` (`minimumQueryLength = 2`); `A/CatalogDrawer.swift` |
| 16 | **Opening, playing or sharing a LessWrong or EA Forum post** | `api.type3.audio/narration/find`, then the narration streams from `dl.type3.audio` | The post's address. The app may read the recording once to line it up with the text, then deletes that copy | `SK/SessionKitFeeds/TypeIIIAudioNarration.swift` (`findEndpoint`); `A/SharedLinkVoiceover.swift`; `A/PublisherAudioTextMapper.swift` |
| 17 | **Removed from the app (#5359, 2026-11-25).** Builds up to 37 had two opt-in Settings switches, "Help make listening maps" and "Look up community maps"; later builds have neither and never call the maps server | None from builds after #5359. Builds 36 and 37 can still reach `/api/v1/maps/transcripts` and `/api/v1/maps/` while the server answers | Nothing from builds after #5359 | `SK/SessionKit/CommunityMapUpload.swift` and `SK/SessionKit/CommunityMapFetch.swift` are kept with no app caller; `scripts/tests/test_server_contact_consent.py` guards that |
| 18 | **The listener connects Zotero** (Settings › Zotero, user ID and API key) or follows a public Zotero group collection; the lists are read when Following opens or is pulled, and a paper's PDF is fetched when the listener adds it (#4341) | `api.zotero.org` (items, deleted items); the PDF from Zotero's file storage or an open copy the entry names (`arxiv.org`, PubMed Central's `pmc-oa-opendata.s3.amazonaws.com`, the `doi.org` target) | The user's own API key, only to `api.zotero.org` (a redirect off that host drops it). It is kept in the Keychain (service `com.spokenmargins.zotero`) | `A/PaperSourcesState.swift` (Keychain store, cookie-less session); `SK/SessionKitFeeds/ZoteroConnection.swift`, `ZoteroPaperReader.swift`, `ArxivPaperLink.swift`, `PubMedPaperReader.swift` |
| 19 | **Off by default.** The listener turns on "Send Margins to Zotero" and answers the first-send question; then one pass, and one a minute while the app is active, including Margins that already exist (#4342) | `POST` and `PATCH` `api.zotero.org/users/<id>/items` | Child notes on the user's own Zotero entries: the Margin's words, the passage around it, the PDF page, spoken or written, the date, and a `Spoken Margins ref`; tagged "Spoken Margins". No audio. Turning it off or disconnecting leaves the notes in Zotero | `SK/SessionKitFeeds/ZoteroNotes/ZoteroNotesAPI.swift` (`base`, `createNotes`, `updateNote`), `ZoteroNoteBody.swift`; `A/ZoteroNoteSync.swift` |
| 20 | **The user adds a Google Doc link**, in the app or from the share sheet (#2998) | `docs.google.com/document/d/<id>/export?format=docx`; redirects followed only to `docs.google.com` and `*.googleusercontent.com` | The link. No cookies or sign-in, so a private Doc fails | `SK/SessionKit/GoogleDocLink.swift`; `A/GoogleDocImport.swift`; `App/SpokenMarginsShareExtension/Sources/SourceLinkShareViewController.swift` (`GoogleDocExportFetcher.fetch`) |
| 21 | **The user downloads an extra voice** in Settings | `huggingface.co` (the model files), `raw.githubusercontent.com` (licence texts), straight from the publishers; no signed catalog is fetched (`catalogURL` is nil) | Nothing beyond the request | `A/VoiceDownloadsModel.swift` (`catalogURL`); `App/SpokenMarginsApp/Resources/VoiceCatalog/catalog-snapshot.json` |
| 22 | **Share as Link's sender check**, same builds and consent as row 13 (#1728, #4137) | `POST /api/v1/attest/challenge` and `/api/v1/attest/register` on the owner's server; Apple's App Attest and DeviceCheck services | An App Attest key attestation, and, when the server asks, a short-lived DeviceCheck token the server passes to Apple to read or set this iPhone's two bits. The server keeps no device identifier | `SK/SessionKit/AppAttestClient.swift`; `A/DeviceCheckTokenProvider.swift`; `A/ShareLinkSender.swift` (`ShareLinkAttestation`, `makeClient`) |
| 23 | **Book clubs**, only in a build with `SM_CLUB_CREATION` on (Debug and the owner's phone builds; off in Release, `project.yml`) (#1799) | `/api/v1/clubs/...` on the owner's server | Posts and the club header, each sealed on the phone with a key that stays in the invite link's `#` part; the server keeps the sealed bytes, the club id, proof hashes and day-precision dates, and deletes a club idle 90 days | `SK/SessionKit/ClubClient.swift`, `ClubSealing.swift`; `A/ClubCoordinator.swift`; `docs/design/club-mailbox.md` section 3 |
| 24 | **The user opens an item's Timeline** that has pictures or a YouTube embed (#2032, #4411; never at import or in the background) | The picture's own address; `i.ytimg.com` for a YouTube video's still | Nothing beyond the request; no cookies, a download that stops at 16 MB, kept in Caches | `A/SourcePictureView.swift` (`previewImageURL`); `SK/SessionKit/SourcePictureLoader.swift` (`maximumBytes`, no cookies) |

Also checked, and nothing leaves the device:

- **Speech recognition** runs on the device. Every request sets `requiresOnDeviceRecognition = true` (`SK/SessionKitAudio/AudioAdapters.swift:297`).
- **Microphone recordings** (Margins) stay in local files. They leave only when the user exports a packet through the share sheet (`A/SharingExperience.swift:868`, `A/ExportScreen.swift:116`, `:204`).
- **Packets** hold the Margins' audio and text, the source URLs, fingerprints, a random sender code made on the phone (one per phone) and an optional sender label the user types (`A/SharingExperience.swift:79`, `:287`). A packet sent as a file goes only where the listener sends it. A packet is uploaded only by **Share as Link**, sealed, after the listener agrees (row 13); the entitlements hold only the app group.
- **ShazamKit** matches against a catalog built on the device (`SK/SessionKitAudio/PodcastAnchorEvidence.swift:285`, `:354`), never Shazam's servers.
- **Safari and widget extensions** make no network calls. The **Share extension** makes one: it fetches a Google Doc's export when a Google Doc link is shared to it (row 20). The Live Activity has no push (`pushType: nil`).
- **Not present anywhere:** analytics, crash reporting SDKs, MetricKit upload, remote push, CloudKit or iCloud, Sign in with Apple, location, contacts, photos, health, StoreKit.
- **Both are called now** (this replaces "never called today"): the server-config fetch (`SK/SessionKit/BridgeManifestStore.swift`, run by `A/BridgeService.swift`; row 14) and the podcast name search (`SK/SessionKit/ITunesSearchSourceResolver.swift`, created in `A/CatalogDrawer.swift`; row 15). Re-check this page when a new request is wired up; `scripts/tests/test_server_contact_consent.py` lists every file that reaches the owner's server.

### Answer per data type

Every answer below is **Not collected** except one: **User content: other** is declared as collected, linked to the user, not used for tracking, because of the Readwise and Zotero syncs (rows 12 and 19). That is the conservative reading; the other answers make "Linked to identity" and "Used for tracking" moot. The reason column says why.

| Apple data type | Answer | Why |
|---|---|---|
| Contact info: name, email, phone, address, other | Not collected | No account or sign-in. The packet sender label is typed by the user and goes only where they send the file (row "Packets" above) |
| Health, fitness | Not collected | No HealthKit |
| Financial: payment, credit, other | Not collected | No StoreKit, no purchases |
| Location: precise, coarse | Not collected | No Core Location. The owner's server sees IP addresses at launch (row 1); see Q1 |
| Sensitive info | Not collected | — |
| Contacts | Not collected | — |
| User content: audio | Not collected (pending the lawyer, redline B6) | Recordings stay on the device and are shared as a file the user sends. In a build with link creation on, **Share as Link** uploads them sealed (row 13); whether that counts as "collected" is the open question in B6 |
| User content: other (Margin text, notes) | **Collected: "Other User Content", linked to the user, not used for tracking** | Only if the listener turns on "Send Margins to Readwise" or "Send Margins to Zotero": Margin text and the passage around it go to their own Readwise or Zotero account (rows 12 and 19). Everyone else's Margin text stays on the device and is shared only as a file the user sends. Nothing goes to OpenAI: that client is removed (row 10). Share links (row 13) and the community-map upload (row 17) also send Margin text or transcripts to the owner's server; see redline B6 for how those might change this answer |
| User content: emails or texts, photos or videos, gameplay, customer support | Not collected | Support is by email from the user's own mail app |
| Browsing history | Not collected | Article and feed URLs go only to the site itself (rows 3, 7) |
| Search history | Not collected | Episode titles (row 4) and words typed in the podcast search box (row 15) go to Apple's iTunes Search to answer the request. The app keeps no search history of its own |
| Identifiers: user ID, device ID | Not collected | None created or sent |
| Purchases | Not collected | — |
| Usage data: product interaction, advertising, other | Not collected | Playback events are logged on the device only (`M:628`). Diagnostics go out only when the user copies them into an email (`A/SettingsScreen.swift:351`) |
| Diagnostics: crash, performance, other | Not collected | No crash SDK. Crash logs reach the developer only through Apple's own opt-in sharing (Xcode Organizer). Check Apple's current guidance on declaring that at submission (#175, "Crash reporting through Xcode Organizer") |
| Surroundings, body | Not collected | — |
| Other data | Not collected | Readwise, Raindrop and Zotero keys go only to the user's own account at that service (rows 9 and 18). The Margin text sent to Readwise or Zotero is under "User content: other" above |

### Mismatches with the privacy manifests

The answers agree with `App/SpokenMarginsApp/Sources/PrivacyInfo.xcprivacy`: it declares `NSPrivacyTracking` false and one collected data type, `NSPrivacyCollectedDataTypeOtherUserContent` (linked, not tracking, purpose App Functionality), which matches the label above. The required-reason API declarations didn't agree with the code in three places. All three are now fixed:

1. **Disk space, main app.** `Packages/SessionKit/Sources/SessionKit/OfflineStorageLedger.swift` (`physicallyAvailableBytes()`) reads `volumeAvailableCapacityForImportantUsageKey` before writing offline audio. Fixed: the manifest now declares `NSPrivacyAccessedAPICategoryDiskSpace` with reasons `E174.1` and `85F4.1` (a refused download tells the listener how many bytes are free), and this is the only disk-space call in the app and SessionKit. Issue: #514.
2. **System boot time, main app.** `ProcessInfo.processInfo.systemUptime` measures elapsed time, for example at `M:646`, `A/SupertonicSpeechPlaybackClient.swift:259` and `A/AutomaticMarginNoteGatherer.swift:19`. Fixed: the manifest now declares `NSPrivacyAccessedAPICategorySystemBootTime` with reason `35F9.1`. Every `systemUptime` read in the app and SessionKit is subtracted from another reading to time something inside the app; no raw uptime value is stored or sent. Issue: #515.
3. **File timestamps, widget.** The widget compiles all of `App/Gate2Shared/Sources` (`project.yml:142-146`), including `SourceLinkHandoff.swift:130-137` and `SpokenMarginsPackageHandoff.swift:96-103`, which read `.contentModificationDateKey`. Its manifest (`App/SpokenMarginsGate2Widget/Sources/PrivacyInfo.xcprivacy`) declares only `UserDefaults`. Fixed: it now declares `NSPrivacyAccessedAPICategoryFileTimestamp` with reason `C617.1`, as the Share extension does. Issue: #516. The Share extension and Safari extension manifests match their code.

### The privacy policy doesn't match either

The draft label above describes the app. The public privacy policy (`Site/privacy/index.html`) says the app "connects to outside services only when needed to retrieve a source you select or when you deliberately share". That misses several things the table shows:

- the launch-time fetches from the developer's own server (rows 1 and 2);
- automatic feed refresh, transcript fetches and Wi-Fi downloads (rows 3, 5, 6);
- a recipient's device fetching the source URLs in a packet someone sent them (row 4);
- Readwise and Raindrop (row 9). The policy now covers the optional Readwise sync of Margin text; check it matches row 12 when #455 lands.
- Zotero, Google Doc links, voice downloads, the share-link sender check, book clubs and Timeline pictures (rows 18 to 24), and the removal of community maps (row 17): the policy covers each since #6186 (2026-12-14).

It also says there is "no developer-operated … backend", but rows 1 and 2 use one. Updating the policy is #455's job; this list is its input.

### Questions for Cole

- **Q1. Server logs. Answered 2026-11-22 (#2034).** The server keeps no visitor addresses: the web server writes no access log, the journals hold none, and the firewall log holds only blocked probes of closed ports. The hosting provider's console offers no firewall, access or network log. The provider may keep its own network logs, which we can't see or turn off; Apple counts data as collected only when the developer or its partners can keep it longer than the request needs, so the label stays at "Other User Content" alone. The owner chose to say this plainly, without naming the provider, rather than ask the provider in writing.

## 2. App Review notes (DRAFT)

> DRAFT. Spoken Margins needs no account and has no purchases. Everything below works on a fresh install.
>
> **Podcasts:**
> 1. On first launch the "Popular podcasts" drawer opens. Follow any show and open an episode.
> 2. Tap Play.
> 3. While it plays, tap the record button to speak a Margin, or type one. The Margin is anchored to that moment in the episode.
>
> **Articles and PDFs:**
> 1. In Safari, open any article and share it to Spoken Margins, or paste its link into Add.
> 2. The app reads the article aloud.
> 3. Text PDFs work the same way.
>
> **Guided tour:** the library starts with a "Welcome to Spoken Margins" item and a Guided Tour.
>
> **Sharing:**
> 1. Open a Margin and choose Share.
> 2. This exports a `.spokenmargins` file through the iOS share sheet.
> 3. Opening that file on another device imports the Margins, placed in that listener's own copy of the source.
> 4. The attached demo file [DEMO PACKET — TO PREPARE] shows this on a public podcast episode.
>
> **Margins from other people (guideline 1.2):** nothing is public and there is no feed, no search and no account. A person's Margins reach you only when they send you a `.spokenmargins` file or, once share links ship [[delete this clause while links are off in the build]], a link. You can hide what they sent and report a link:
> 1. Open an item that has a friend's Margins, open the "About this file" disclosure on the friend's card and tap **Hide this sender**. Their Margins disappear from every list and from playback on this phone. Nothing is deleted.
> 2. Settings › **Hidden senders** lists everyone you have hidden, each with **Show again**.
> 3. To hide one Margin and keep the rest, tap **Hide this Margin** on its card in the item, or open it from the Margins tab and tap **Hide this Margin**. It disappears from every list and from playback on this phone. Settings › **Hidden Margins** lists each one with **Show again**.
> 4. Margins that came from a share link also show **Report this link**, which opens the link's page in the browser, where a short form needs no account. The server stops serving a reported link at once and the developer reads the report record and can remove a link by its id. Nobody reads the reported content, because shares are end-to-end encrypted.
> 5. A friend who opens your share link in a browser can answer through it (#4675). Answers reach only the phone that made the link; the link lets a friend add an answer but never read the box. On an answer's card, About offers **Stop answers through this link**, after which new answers through that link don't arrive, and **Report this answer**, a short in-app form that sends the report to the developer and, by default, also stops answers. A reported answer is hidden on this phone at once.
> 6. The contact address for anything else is in Settings › Help & Diagnostics › Support.
>
> **Voices:** the James and Lily voices run on the device. They require accepting the in-app Terms of Use, which supplement Apple's standard EULA. The system voice works without it.
>
> **Permissions:** the microphone is used only to record the Margins you speak. Speech recognition runs on the device.
>
> **Background audio** keeps narration and podcasts playing with the screen locked.
>
> Contact: [SUPPORT CONTACT — TO FILL].

Facts behind the draft:

- First-run content: `M:1836-1848` and `M:2569` (welcome item), `M:1850` and `M:1961` (Guided Tour), `A/CatalogDrawer.swift:45` (the bundled starter catalog, 133 shows since #1732).
- Content types: `A/ExperienceAddSourceFlow.swift:441-449`.
- Package type: `project.yml:92-114`.
- Terms gate: `docs/legal/spoken-margins-terms.md`.
- Purpose strings: `project.yml:119-120`.
- Background modes: `project.yml:122-124`.
- The podcast drawer now has a search box (row 15), so the reviewer can also find a show by typing its name. The notes above still start from the drawer or a pasted link, which need no typing.
- **Demo packet:** the repo has none. `Contracts/fixtures/interjection-packages` holds JSON descriptions, not packets. Before submitting, export one from a TestFlight build on a public episode and attach it.

## 3. Listing (DRAFT)

**Name:** Spoken Margins (`project.yml:67`). **Subtitle, DRAFT:** "Talk back to what you listen to".

**Description, DRAFT:**

> DRAFT. Spoken Margins turns articles, PDFs and podcasts into something you can listen to and answer back.
>
> Listen to a podcast episode, or have an article or PDF read aloud by an on-device voice. When something strikes you, speak or type a Margin. It's pinned to that exact moment in the source.
>
> Share your Margins as a small file. A friend opens it and hears your thoughts at the right place in their own copy of the same episode or article.
>
> - Podcasts from Apple Podcasts, Spotify or RSS links, plus a starter list of popular shows.
> - Articles from Safari, the share sheet or a pasted link, and text PDFs.
> - Natural on-device voices; nothing you record is uploaded.
> - No account, no ads, no tracking.

**Keywords, DRAFT** (100 characters max; this is 96): `podcast,notes,annotate,read aloud,text to speech,listening,margins,articles,pdf,voice memo,share`

**Category:** Productivity (`project.yml:68`, `LSApplicationCategoryType`). **Secondary, DRAFT:** Education.

**Age rating questionnaire, DRAFT:**

| Question | Draft answer | Why |
|---|---|---|
| Unrestricted web access | No | No in-app browser. The only web view is hidden and pulls text from a link the user adds (`A/AppOwnedReadablePageExtractor.swift:30-60`) |
| User-generated content, messaging or chat | No | Margins are shared only as files the user sends. There's no public feed, profile or comment |
| Violence, sexual content, drugs, gambling, horror, medical | None | The app ships no such content |
| Profanity or crude humor; mature themes | **Cole's call, Q2** | See below |
| Contests, loot boxes, in-app purchases | None | No StoreKit |
| Parental controls, age assurance | None | — |

**Q2. Explicit shows in the starter list.** 48 of the 192 bundled podcasts are marked explicit (`Site/onboarding/catalog/v1/catalog.json`, bundled via `project.yml:33`). The model carries the flag (`SK/SessionKit/SourceCatalog.swift:112`), but the drawer neither shows nor filters it. The options:

1. Hide explicit shows from the starter list. The low rating stays honest, at the cost of fewer starter shows.
2. Keep them and answer "infrequent/mild" for profanity and mature themes. That gives a higher age rating.

My pick is option 1, as a small follow-up. Users can still add any feed they like, as in any podcast app.

**Support URL, DRAFT:** `https://spokenmargins.com/support/` (`Site/support/index.html`; the app links it at `A/SettingsScreen.swift:340`). **Privacy policy URL, DRAFT:** `https://spokenmargins.proximitytoprogress.com/privacy/`. **Support contact:** [SUPPORT CONTACT — TO FILL]. Check both URLs are live before submitting.

**Export compliance (checked 2026-12-14, #6196):** keep `ITSAppUsesNonExemptEncryption: false` (`project.yml:281`). This is an agent's reading of Apple's pages and the EAR, not legal advice; the one open point is question 7 in [attorney-questions.md](../legal/attorney-questions.md).

- **Why `false`.** Apple's key means the app "either uses no encryption, or only uses encryption that's exempt" ([ITSAppUsesNonExemptEncryption](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)), and its documentation table asks for nothing when an app "uses encryption limited to that within the Apple operating system" ([Export compliance documentation](https://developer.apple.com/help/app-store-connect/reference/export-compliance-documentation-for-encryption/)). Every place the app encrypts data to keep it secret goes through Apple's own frameworks: HTTPS through `URLSession`, and AES-256-GCM through CryptoKit to seal share links, replies and book-club posts on the phone (`SK/SessionKit/ShareLinkSealing.swift:116`, `SK/SessionKit/ClubSealing.swift:127`, `SK/SessionKit/ReplyBox.swift:84,113`). Keychain items (`A/KeychainStore.swift:18`) and file protection (`SK/SessionKit/LinkListHandoffFolder.swift:57`) are the operating system's own.
- **The app's other cryptography is not for secrecy.** HMAC-SHA-256 for share-link open tokens and podcast map fingerprints (`SK/SessionKit/ShareLinkOpenedToken.swift:19`, `SK/SessionKit/EpisodeMapModels.swift:221`), Curve25519 signature checks on the voice catalog (`SK/SessionKit/VoiceModelCatalogVerifier.swift:139`), App Attest and SHA-256 hashes are authentication, signatures and integrity, which the EAR leaves out of "cryptography for data confidentiality" (Category 5 Part 2, 5A002.a Technical Note 1).
- **The one algorithm the app implements itself** is blind RSA for Privacy Pass tokens (`SK/SessionKit/PrivacyPassToken.swift`, `SK/SessionKit/BlindRSAInteger.swift`, RFC 9474), because CryptoKit has no RSA. It is a signature scheme, and nothing in the app calls it yet (`PrivacyPassToken.swift:18`). Check this answer again the day it is wired in.
- **No third-party cryptography.** The linked packages are ML and speech code plus ZIPFoundation (`project.yml` packages, `Packages/SessionKit/Package.swift`), and none is a crypto library. swift-crypto is linked only in the Linux test build. Their compiled binaries were not inspected.
- **No year-end self-classification report.** Apple warns that an app with exempt encryption "might" owe one ([Complying with encryption export regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations)). Under 15 CFR 740.17(e)(3) (eCFR, 2026-12-01), that report covers mass-market encryption *components* and 'executable software' taken from hardware components, plus non-mass-market items. A complete consumer app sold on the App Store meets the mass-market note (Note 3 to Category 5 Part 2) and is 5D992.c, with no report.
- **France.** A French declaration is needed only for "an industry standard algorithm, not provided within the Apple operating system" (Apple's table above). The app has none in use today; Privacy Pass would need a look when it ships.
- **Not read:** the wording of App Store Connect's own encryption questions, which sits behind sign-in. Apple's public pages above are what this rests on.

## 4. Developer-only UI in a Release build

**None is reachable by a user.**

- **Settings → Developer** (reset library, sample content, runtime profile, the listening-map editor) is inside `#if DEBUG` (`A/SettingsScreen.swift:368-414`).
- **"Create Recipient Test Session"** (#150) shows only in Debug (`A/Gate1RootView.swift:138-148`).
- **The OpenAI settings** are gone, not hidden: the client and its settings were removed (#2845, row 10 above).
- **The `spokenmargins://` URL handler** (`M:8386-8454`) has no reset or seed routes.
- **The extensions** have no developer UI.

Test hooks are still compiled into Release, though. None has a button; they can only be reached with a launch argument or environment variable, which Xcode and XCTest can pass and a user or App Review can't. One of them deletes the library, so they should still be compiled out: issue #517.

- `--ui-testing` calls `resetAndSeed()`, which deletes the library and loads a fixture (`M:1830`, `M:2479`). Other `--ui-testing` hooks install fake resolvers and seed data (`M:1041`, `:1288`, `:1304`, `:1341`, `:1349`, `:14877`, `:14900`).
- `SPOKEN_MARGINS_UI_TEST_RECORDING=1`, with `--ui-testing`, swaps the microphone for a recorder that writes a generated tone, and speech recognition for a fixed transcript (`UITestingLaunchSeedWriter.swift`, #685).
- A second "Create Recipient Test Session" button with no guard sits in a view nothing opens (`A/SharingExperience.swift:932`).
- `project.yml:34-37` bundles the test fixtures (about 2 MB) into the app for `resetAndSeed`.

Copy that reads as internal, for the listing pass rather than an issue: `A/SettingsScreen.swift:264` ("disabled in this release") and `A/HelpScreen.swift:85-86` ("future server-hosted option").

## 5. Download size input for #175

Since #1820 the app no longer bundles Supertonic; listeners download it in Settings › Voices. The download is all 23 files (the 16 model files marked `downloaded` in the manifest, the licences and the notice), 148,065,254 bytes, and the app shrinks by the 147,709,674 bytes of model files. Before #1820, the bundled Supertonic 3 INT8 voice was **148,065,254 bytes (148.1 MB, 141.2 MiB)** across 23 files. The four ONNX models are 144,508,203 bytes of that. Source: the sum of `bytes` in `App/SpokenMarginsApp/Resources/Supertonic/asset-manifest.json`. The onnxruntime framework comes on top of that. The real download and install sizes come from App Store Connect's size report for a TestFlight build.

## 6. Licenses and the EULA (#449 item 7)

Checked on `next` at `c951fdb` (2026-10-01). Paths are shortened: `L/` is `App/SpokenMarginsApp/Resources/Supertonic/licenses/`.

### The listing's license text

`docs/legal/spoken-margins-terms.md` already settles the structure: the App Store listing uses **Apple's Standard EULA**, with no custom EULA in App Store Connect. The versioned Spoken Margins Terms of Use supplement it.

- Bundled copy: `App/SpokenMarginsApp/Resources/Legal/SPOKEN_MARGINS_TERMS_OF_USE.txt`.
- Public copy: `https://spokenmargins.com/terms/` (`Site/terms/index.html`).
- The Terms carry the Open RAIL-M paragraph 5 and Attachment A restrictions as an enforceable provision (`SPOKEN_MARGINS_TERMS_OF_USE.txt:18-20`), as paragraph 4(a) requires.
- The app asks the listener to accept the Terms before James or Lily speaks, and checks acceptance again where it renders speech.

The Standard EULA field can't carry extra text, so the listing points to the restrictions in two places:

1. **Last line of the description, DRAFT:**
   > DRAFT. The on-device voices are licensed under the Open RAIL-M License, whose use restrictions are part of the Spoken Margins Terms of Use: https://spokenmargins.com/terms/
2. **App Review notes:** the "Voices" paragraph in section 2 already says the voices require accepting the Terms, which supplement Apple's Standard EULA.

**Q3, for the attorney (#455).** Is a supplement the listener accepts before the voice speaks enough for paragraph 4(a)? Paragraph 4(a) covers any agreement "governing the use and/or distribution" of the model. The model ships to every user under the Standard EULA, but only listeners who choose James or Lily accept the Terms (`SPOKEN_MARGINS_TERMS_OF_USE.txt:10`). The alternative is a custom EULA in App Store Connect: Apple's Standard EULA terms plus the Terms of Use, so everyone who downloads the app agrees to the restrictions.
- **Keep the supplement, as built.** Nothing to change. The gate already covers the only use of the model, but distribution to listeners who never accept is the open point.
- **Custom EULA.** It covers distribution too. It's one more document to keep in step with the Terms.

My pick: ask the attorney. If the answer isn't clear before submission, use the custom EULA, because it's the cautious reading and costs one paste in App Store Connect.

### Every bundled third-party license

| Component | Where it ships | License | App Store distribution | What it asks of us | Met? |
|---|---|---|---|---|---|
| Supertonic 3 model and preset voices (Supertone) | App, `Resources/Supertonic` | BigScience Open RAIL-M (`L/SUPERTONIC_MODEL_OPENRAIL-M.txt`) | Allowed. Paragraph 4 permits distribution "in any medium", subject to 4(a)–(d) | 4(a) restrictions as an enforceable provision and notice to users; 4(b) a copy of the license; 4(c) notices on modified files; 4(d) keep attribution | 4(a): built (the Terms and the voice gate), but whether it's enough is Q3. 4(b): yes, the license is bundled and shown in Settings > Privacy & Legal > About & Legal > Legal · On-Device Voice (`App/SpokenMarginsApp/Sources/SpokenMarginsApp/SupertonicLegalView.swift:19-23`). 4(c): **partly**. `L/THIRD_PARTY_NOTICES.txt` says the INT8 graphs are modified, quantized derivatives that were renamed, but the license asks for "prominent notices" on the modified files, and the `.onnx` files themselves carry none: #630. 4(d): yes, the same notice |
| Supertonic Swift inference code (Supertone) | App | MIT (`L/SUPERTONIC_CODE_MIT.txt`) | Allowed | Keep the copyright and permission notice | Yes, bundled and linked from the same screen |
| INT8 model conversion (k2-fsa sherpa-onnx) | App (the converted graphs) | Apache-2.0 (`L/SHERPA_ONNX_APACHE-2.0.txt`) | Allowed | Section 4: a copy of the license, notice of changes, and any NOTICE file | Yes. The license is bundled and linked, and the change is described in `L/THIRD_PARTY_NOTICES.txt` |
| ONNX Runtime 1.24.2 (Microsoft), via `onnxruntime-swift-package-manager` | App, linked framework | MIT (`L/ONNXRUNTIME_MIT.txt`) | Allowed | Keep the notice | Yes, bundled and linked |
| ONNX Runtime's own third-party components | Inside the framework | Listed in `L/ONNXRUNTIME_THIRD_PARTY_NOTICES.txt`: MIT, BSD, Apache-2.0 (including OpenSSL), zlib, Boost, ISC, the Unlicense (G3log), the PIL/HPND license, public domain (SQLite), the Intel Simplified Software License, and MPL-2.0 (Eigen) | Allowed. None is GPL or LGPL; the only copyleft is Eigen's MPL-2.0, which is file-level | Keep the notices. MPL-2.0 §3.2 also asks that recipients be told where Eigen's source is | Yes. The file is bundled and linked unchanged. Microsoft's notice gives its source-request address, and Eigen is unmodified and public at gitlab.com/libeigen/eigen |
| ZIPFoundation 0.9.21 (Thomas Zoechling) | App, Swift package | MIT (`App/SpokenMarginsApp/Resources/Legal/ZIPFoundation-LICENSE.txt`) | Allowed | Keep the notice "in all copies" | The file is in the app bundle, but no screen shows it. Fine for MIT; adding it to the Legal screen is good practice (#630) |
| Defuddle 0.19.5 (Steph Ango) | App, Safari extension and Share extension, compiled into `browserTextCapture.js` and `SourceLinkPreprocessor.js` | MIT (`App/SharedResources/Defuddle-LICENSE.txt`, and a copy in the Share extension) | Allowed | Keep the notice | The file is bundled beside each script but not shown in the app |
| Defuddle's bundled dependencies: turndown, temml, mathml-to-latex, @xmldom/xmldom | The same two scripts | MIT (per `package-lock.json`) | Allowed | Keep each notice | **No.** `Tools/BrowserExtraction/build.mjs` builds with `legalComments: "none"` and copies only Defuddle's LICENSE, so these notices ship nowhere: #630 |
| Swift packages | — | — | — | — | Only onnxruntime and ZIPFoundation (`Packages/SessionKit/Package.swift:21-30`, `Package.resolved`). `swift-crypto` is Linux-only (`Package.swift:139-142`) and never ships |

Data bundled in the app that isn't open-source software:

- **Starter podcast catalog.** `Site/onboarding/catalog/v1/catalog.json` is bundled (`project.yml:33-34`). Since #1732 it is built from a hand-picked list of shows (`research/B1/shows.json`), and each row's title, author, description and artwork URL come from that show's own feed. It carries no Apple chart data and no Apple-hosted artwork; `scripts/validate-contracts.py` fails the build if either returns. It used to be built from Apple's Top Charts RSS feeds: see "The starter podcast catalog" below (#632).
- **Test fixtures and traces.** Since #3075 the app bundles only `Contracts/fixtures/items`, `maps` and `capabilities` (about 70 KB, written for the tests), which first-run seeding and the test hooks read. The saved iTunes Search responses, feeds, OPML and `Contracts/traces` stay in the repository, and `scripts/third_party_notices.py` fails if an app target bundles a fixture folder no app source reads.

No bundled license forbids App Store distribution or conflicts with Apple's Standard EULA. None is GPL or LGPL, and the only copyleft is Eigen's file-level MPL-2.0, satisfied by the source pointer above.

Follow-up issues: #630 (notices for Defuddle's bundled dependencies, a modified-files notice beside the model, and an in-app screen for every license) and #632 (the starter catalog's terms).

### The starter podcast catalog (#632)

Checked 2026-10-03 on `next` at `b26e133`. This is research, not legal advice.

**Settled 2026-10-17 (#1732):** Cole picked option 3 below, and the bundled catalog is rebuilt that way, so the rest of this section describes the catalog before that change (content version 2). It is kept as the record of why. Search results in the podcast list's search field (#471) still load artwork from Apple's image server; that is a separate path.

**Short answer: not clearly allowed.** No public Apple term we found grants a right to bundle a list built from the Top Charts feeds in an app. (Apple Media Feeds, the bulk data "for partners to fully incorporate aspects of content into a website or app", is a partner program we're not in.) The artwork terms that do exist allow it only on pages that promote it, beside a link to Apple's store, which the drawer doesn't have. So the question goes to the attorney (Q19 in `docs/legal/attorney-questions.md`, #455).

**What ships.** `catalog.json` (content version 2) has 200 shows:
- **192 from Apple.** They come from 12 US Top Charts genre feeds on the legacy iTunes RSS endpoint (`https://itunes.apple.com/us/rss/toppodcasts/limit=40/genre=<id>/json`), filled in through the iTunes Lookup API (`provenance` ids `apple-top-us-*` and `itunes-lookup`).
  - Each row bundles the title, author, the publisher's feed URL, the Apple Podcasts id, the chart rank and the explicit flag (48 of the 192 are explicit).
  - Each row also bundles an `artworkURL` on Apple's image server (`is1-ssl.mzstatic.com`). The image isn't in the bundle: the drawer loads it from Apple at runtime (`CatalogDrawer.swift:269`). The drawer shows no Apple attribution and no link to Apple Podcasts.
- **8 hand-picked** Substack publications (`hand-picked-writers`), with Substack-hosted artwork. They are not affected.

**The terms that apply.**

1. **The chart feeds carry no license.** The feeds themselves say only `"rights": "Copyright 2008 Apple Inc."` (legacy endpoint) or `"copyright": "Copyright © 2026 Apple Inc. All rights reserved."` (the current `rss.marketingtools.apple.com` API), as fetched 2026-10-03. Apple's marketing-tools page describes the RSS Feed Generator only as: "You can add these feeds to your website or view them using a standard RSS feed reader." ([Marketing Resources & Tools](https://performance-partners.apple.com/tools)). The generator site links no terms of its own.
2. **Apple's website Terms of Use may cover the rest.** They govern apple.com and the sites it links to; whether that reaches the feed endpoints and the `mzstatic` image server is itself a question for the attorney. They say: "Except as expressly provided in these Terms of Use, no part of the Site and no Content may be copied, reproduced, republished, uploaded, posted, publicly displayed, encoded, translated, transmitted or distributed in any way (including "mirroring") to any other computer, server, Web site or other medium for publication or distribution or for any commercial enterprise, without Apple's express prior written consent." "Content" includes "the design, structure, selection, coordination, expression, "look and feel" and arrangement of such Content" ([Apple Website Terms of Use](https://www.apple.com/legal/internet-services/terms/site.html)). A ranked chart is a selection and arrangement.
3. **Artwork and Lookup data come under the Search API's Promo Content terms.** "Developers may use promotional content in the API, including previews of songs, music videos, album art and App icons only to promote store content and not for entertainment purposes." In full, Promo Content may be used "for the purposes of promoting the subject of the Promo Content; provided such Promo Content: (i) is placed only on pages that promote the content on which the Promo Content is based; (ii) is proximate to a "Download on iTunes" or "Download on App Store" badge (as approved by Apple) that acts as a link directly to pages within iTunes where consumers can purchase the promoted content; [...] (v) is not used for independent entertainment value apart from its promotional purpose; and (vi) is not used to promote any other goods or services." ([iTunes Search API, Legal](https://performance-partners.apple.com/search-api)). The drawer shows Apple-hosted artwork with no Apple badge or link, inside an app that is not Apple Podcasts.
4. **App Review checks for permission.** Guideline 5.2.2: "If your app uses, accesses, monetizes access to, or displays content from a third-party service, ensure that you are specifically permitted to do so under the service's terms of use. Authorization must be provided upon request." Guideline 5.2.1: "Don't use protected third-party material such as trademarks, copyrighted works, or patented ideas in your app without permission" ([App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)). We have no authorization to show.

**What is probably fine.** Plain facts, such as a show's title, author and feed URL, are generally not protected one by one, and podcast apps routinely show the artwork a publisher puts in its own public feed (`<itunes:image>`). Rebuilding the rows from each publisher's feed avoids Apple's terms for everything except the choice of shows.

**Options for the attorney question:**
1. **Keep it as built.** Nothing changes. It relies on the terms above not reaching a bundled list, and on App Review not asking for authorization.
2. **Fetch it only from the server.** The app stops bundling `catalog.json` and downloads it on first run. This doesn't change the answer: the server, a public website, would republish the same Apple-derived list and artwork links. It also leaves first-run onboarding empty when the network is down.
3. **Rebuild it from the publishers' own feeds.** The catalog build reads each show's title, author and artwork from its own RSS feed. It drops the Apple chart ranks and the `mzstatic` artwork URLs, and picks the shows by hand per subject, informed by several public lists rather than copied from one chart. The drawer code doesn't change. This costs one build-script change and a curation pass.

**My pick: option 3** before submission, whatever the attorney says about option 1. It costs little and leaves nothing to show App Review under 5.2.2. The attorney question is still worth asking: whether choosing shows while looking at Apple's charts is a problem, and whether option 1 is safe for the TestFlight beta in the meantime.

## 7. Points from the Apple agreement (#2847)

Added 2026-10-31 from the Apple Developer Program License Agreement and TestFlight terms. Each line is either an action for submission or a check with its result. Section numbers are the agreement's. Not legal advice; the attorney list (#2841) covers the contract points.

1. **Mac and Vision Pro (6.3). Action.** iPhone and iPad apps are offered on Apple silicon Macs and Apple Vision Pro automatically unless we opt out in App Store Connect (Pricing and Availability). `project.yml` sets no opt-out and the app has never been tested there. Opt out of both before submission unless a Mac and Vision Pro pass has been run.
2. **Beta App Review (6.5). Action.** A significant change to an externally tested build needs a new Beta App Review. Treat Co-op, cloud voices and any server feature as significant, and upload them with Notes for Review that describe them (this matches the build-setting gate in AGENTS.md).
3. **Testers (7.4B). Action.** Keep a legal basis for each tester's email address, stop contacting anyone who asks, and remember that we answer for what a public invite link brings in. Prefer named groups over a public link.
4. **No fees in TestFlight (7.4B). Not applicable today.** The app has no StoreKit and no purchase. Any purchase tested in TestFlight must be free. Charging anywhere needs the separate paid-apps agreement (Schedule 2) and In-App Purchase; cloud voices stay a free trial until then.
5. **Age rating (7.9, Schedule 1 section 4.2). Action.** Answer the questionnaire accurately. The app opens user-chosen web pages and feeds (hidden view, no browser) and shares user-made content as files. Section 3's draft answers and Q2 (explicit shows) cover it; re-answer if Co-op adds anything that looks like a feed or profile.
6. **Apple SDKs stay on Apple hardware (2.6); signing material stays off hosted CI (5.1, 2.9). Checked 2026-10-28.** `.github/workflows` holds no signing material. Re-check whenever a workflow is added or the VPS runner changes (#2383 takes it out of CI). No Apple SDK, simulator or Xcode runs on the Linux VPS.
7. **Foundation Models output (3.2(h)). Checked 2026-10-31.** `LanguageModelSession` appears only in `App/SpokenMarginsApp/Sources/SpokenMarginsApp/LocalFoundationModels.swift`, on device, for listening-map labels and summaries. Nothing writes its output to a training set or tunes another model. Re-check if a feature saves model output as examples. **What goes in, checked 2026-11-05:** scene transcripts of audio items (podcasts and imported audio), a listener's Margin notes, and listeners' Margins for reaction summaries. No plain article or PDF text. The owner's rule of 2026-11-05, until the lawyer answers: any source may go in, and model-written map text leaves the device only when the source is marked public. Packets and exports don't check this yet; #3449 builds that gate and #3450 extends summaries to text, PDFs from Files included. Confirm #3449 has shipped before submission.
8. **Public repo and pre-release software (9.2). Check at submission.** `docs/testing.md` says to build with Xcode 27 and iOS 27 (lines 39 and 45). Confirm Xcode 27 and iOS 27 are released, not beta, on the day the repo goes public; if either is still beta, reword those lines to "the current Xcode" first. Nothing else in the repo quotes beta Apple material that this check found.
9. **Safari web extension (Attachment 7, 3.3.7E). Checked 2026-10-31.** `App/SpokenMarginsBrowserTextExtension/Resources/manifest.json` asks for `activeTab`, `nativeMessaging` and `scripting` only: no `tabs`, `history`, `webNavigation` or host permissions. It runs when the listener taps it and sends the selected or readable text to the app. Keep one purpose; a new permission needs a note here.
10. **Public statements about Apple (9.4, 2.6). Action.** Say nothing about our relationship with Apple (no "partner", "approved by", "works with Apple" claims) in the site, listing or README. Apple names and logos (App Store badge, "Made for iPhone") follow Apple's guidelines. Search `Site/` and `README.md` for these before launch.
11. **Accessibility changes by listeners (3.3.4(A)(viii)). Read 2026-11-05; no app change.** Listeners may use Apple's tools to make subtitles, translations and summaries of content in the app. The owner's call is to hold nothing for this; counsel gets the one line under question 1 of [attorney-questions.md](../legal/attorney-questions.md).

## 8. Accessibility Nutrition Labels (#6195)

Added 2026-12-14 at `main` `02dc04c`. **Nothing here has been entered in App Store Connect.** Entering the answers is the owner's step (#173).

**What this chapter needs from the owner: nothing yet.** Today no label can honestly be claimed, because no session has run Apple's checks on the app's common tasks; the follow-up issue (#6267) runs them on a test simulator and fills in the answers below. The labels are voluntary today, and Apple says they will be required for new apps and updates later ([overview](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/overview-of-accessibility-nutrition-labels), read 2026-12-14).

### How Apple decides

A label may be claimed only when a listener can finish every common task of the app with that feature on. Apple's common tasks are the app's main purpose (what the listing and screenshots promise), the first launch and onboarding, login, purchases and settings. For Spoken Margins that means adding an item (a link, a page from Safari, a file, a podcast), listening to it, recording and hearing a Margin, sharing Margins and opening a friend's, the first-run flow and Settings. The app has no login and no purchase today (no StoreKit; section 7, point 4), so those two don't apply. Answers are given per device: the app runs on iPhone and iPad, and has a Watch app, which needs its own answers.

Each answer below is one of three words. **Supported** means a check on a test simulator or device passed for every common task. **Not yet** means a check failed, or the app lacks the feature, and names the issue that fixes it. **Unknown** means only tests or code point the way, which is not enough to claim it: "the code says, not seen". No answer here rests on reading code alone.

### VoiceOver

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/voiceover-evaluation-criteria)): every element can be reached and used with VoiceOver alone; controls have short, accurate labels with their state spoken; reading order is logical, with no skips or loops; a sheet takes focus; long-presses and drags have a VoiceOver action instead.

Answer: **unknown.** The evidence points the right way. Xcode's accessibility audit runs over the article, recording, sharing and add-item screens and fails on any unnamed control or too-small tap target (`App/SpokenMarginsAppUITests/VoiceOverAuditUITests.swift`), but it runs only when a phone build is cut, and it does not drive VoiceOver. Its own header says the by-ear pass is still owed. Unit tests cover the playback bar, Margin rows, row labels, Live Activity and VoiceOver announcements (`PlaybackBarAccessibilityTests`, `MarginRowAccessibilityTests`, `RowAccessibilityLabelTests`, `VoiceOverAnnouncementsTests`), and rows offer VoiceOver actions in place of long-press (#1917). The gap: nobody has walked the common tasks with VoiceOver on. A missed announcement on a friend's pinned Margin card is open as #6255.

### Voice Control

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/voice-control-evaluation-criteria)): every tappable element works with "Show numbers" and "Show names", and its spoken name matches its visible text; swipes and long-presses have a spoken alternative; recording can be started and stopped by voice; text fields take dictation and editing.

Answer: **unknown.** Voice Control names come from the same labels as VoiceOver, and the record button, Filter, Sort and a few others carry extra spoken names (`accessibilityInputLabels`, guarded by `MarginRecordNamesTests`). A Margin can be ended by saying "stop margin" (#3940). The gap: nobody has tried "Show names" across the common tasks, and swipe-only actions (the edge swipe back to the Library, scrubbing) have not been tried by voice.

### Larger Text

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/larger-text-evaluation-criteria)): body text grows to at least 200% of the default (Dynamic Type passes 200% at AX3 and 300% at AX5) without overlap or severe truncation; text that is cut short is available in full elsewhere; Zoom doesn't count. On the Watch the bar is "larger than 140%".

Answer: **unknown, closest to supported.** This is the most tested of the nine. Every design pass checks the largest size, AX5, and asks that the main action stays reachable with nothing cut short (`ops/claude/design-pass-brief.md`). Layout tests render the dock, play queue, footnote card, Next Margin pill, share sheet, clubs and live sessions at large sizes (`AdaptiveStackFitTests`, `PlaybackDockLayoutTests`, `ClubScreenLargeTextTests` and others), and the Test Desk has looked at many screens at AX5 for their pull requests (#5803, #5957, #5968, #5790). The player's icon line stops growing at AX3 on purpose and offers the Large Content Viewer instead. The gap: no single pass has covered every common task at AX3 and AX5, and the Watch app has not been checked.

### Dark Interface

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/dark-interface-evaluation-criteria)): the app is dark by default, or the listener can keep it dark (system Dark Mode counts); no bright flashes; contrast holds in dark mode, also with Increase Contrast on.

Answer: **unknown, closest to supported.** The app follows the system's Dark Mode and doesn't force light anywhere (the code says, not seen); the player's Listening options sheet and sleep timer are drawn dark in both themes. Every colour pair is measured in light and dark by the contrast tests (below), and the screen tours capture each screen in both appearances. The gap: no pass of every common task in dark mode, looking for white flashes (web pages loading, sheets, the share extension).

### Differentiate Without Color Alone

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/differentiate-without-color-alone-evaluation-criteria)): no common task relies on colour alone; test with the Grayscale colour filter; shape, order, icons or words carry the meaning, by default rather than behind a setting.

Answer: **unknown.** It is a standing project rule, since the owner is red-green colourblind, and code follows it in places (the selection circle changes shape, unread club posts are spoken as "new", the share sender's icon is never the only cue). The app also honours the system's Differentiate Without Color setting (`AccessibilityPreferences.swift`, tested in `AccessibilityFixProofTests`). The gap: nobody has walked the common tasks with the Grayscale filter on.

### Sufficient Contrast

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/sufficient-contrast-evaluation-criteria)): text at 4.5 to 1 against its background; controls and state indicators at 3 to 1; checked in light and dark, and with Bold Text, Increase Contrast and Reduce Transparency on.

Answer: **unknown, closest to supported.** A host test measures every registered colour pair in light and dark, text pairs at 4.5 to 1 and other pairs at 3 to 1 (`Packages/SessionKit/Tests/SessionKitCoreTests/ExperienceColorContrastTests.swift`), with more for the Watch plates, Live Activity, the share extension and the Settings tiles. The only pairs below their floor are the faint default borders and input fills, kept faint on purpose; with Increase Contrast on, the borders reach 3 to 1 (#1922). The gap: the test checks the design's colours, not what is drawn on glass and blur, and nobody has looked at the common tasks with Increase Contrast and Reduce Transparency on.

### Reduced Motion

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/reduced-motion-evaluation-criteria)): with Reduce Motion on, no parallax, animated blur, spinning or multi-speed motion; moving pictures stop or get a stop control; motion that carries meaning is replaced by a fade or colour change rather than removed.

Answer: **unknown.** Nearly 30 files read the Reduce Motion setting, the design brief asks for a still form of every animation, and two source scans guard it (`scripts/tests/test_reduce_motion.py`, `scripts/tests/test_no_phase_animator.py`). The gap: nobody has walked the common tasks with Reduce Motion on.

### Captions

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/captions-evaluation-criteria)): time-synchronized text for video, or a good transcript of audio-only content such as podcasts; listeners can tell which media has text; if captioned content is rare, don't claim it.

Answer: **unknown.** The app plays no video. Articles, PDFs and transcripts are read aloud from text the listener can see, with the sentence being read highlighted (J1 in `docs/journeys.md`), and voice Margins are written out as words. Podcasts show a transcript only when the show publishes one, and many don't. Whether that counts as "rare" is the open question: the most likely honest answer is to claim Captions only if a check shows that text is on screen for every item the app voices itself, and that podcasts without a transcript are plainly marked as such. Apple's page does not say how an app that mostly reads text aloud should answer.

### Audio Descriptions

Apple's criteria ([page](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/audio-descriptions-evaluation-criteria)): spoken descriptions of on-screen events in video and other time-based visual content; don't claim it if little or no described content exists.

Answer: **don't claim it.** The app has no video and no time-based visual content (no `AVPlayerViewController`, `VideoPlayer` or `AVPlayerLayer` in the app). Leave the label unselected. Re-check if onboarding ever gets a video.

### What would change these answers

The check that settles the unknowns is #6267: one Test Desk pass over the common tasks on a test simulator, per feature, with captures. Each failure it finds becomes its own issue and turns that answer into **not yet**; each full pass turns it into **supported**. Re-run the pass before each App Store submission, because Apple asks for the labels to be re-checked with every update.
