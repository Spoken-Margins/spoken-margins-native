# Landmark fingerprints: placing a friend's podcast Margins in another copy (#6017)

A podcast episode reaches two listeners as two different files when the host inserts ads per download. A Margin saved at 31:20 in one copy can sit at 33:05 in the other. This note is the contract the web listener and the app share for finding the right place without a server.

## What travels in the packet

The sender's app or web listener fingerprints the 8 seconds of the episode before each Margin (`clip`) and, when it can, the 8 seconds after it (`after`). The fingerprints go in one optional packet part:

- kind `landmark_fingerprints`, schema `spoken-margins.landmark-fingerprints.v1`, path `artifacts/landmark-fingerprints.json`, `required: false`.
- No new required capability. Builds that don't know the part skip it, so the packet still opens there (`LandmarkPacketShippedReaderTests`).
- Body: `{id, schemaVersion, algorithm: "sm-landmark-v1", margins: [{packageScopedId, clip: {clipStartMs, clipEndMs, hashes}, after?}]}`. `hashes` is base64 of 5 bytes per landmark: a 24-bit key and a 16-bit frame, big-endian.
- Readers keep at most 500 entries, clips 3 to 30 seconds long with 1 to 4000 hashes. An entry whose `after` is bad is dropped whole; the first entry for a Margin wins. A part that fails these rules is skipped, never a reason to refuse the Margins.
- Only hashes travel: no audio, and never the address the sender's copy was fetched from.

## The fingerprint (`sm-landmark-v1`)

Both sides must produce the same hashes from the same samples. Change any number here only together with the algorithm name and the shared cases in `Contracts/fixtures/landmark-fingerprint/cases.json` (regenerate with `Web/src/shared/landmark/make-fixture.ts`).

1. Audio is decoded to 8 kHz mono floats.
2. Log-magnitude spectrogram: 1024-point FFT, Hann window, hop 256 samples (32 ms frames). Bins 10 to 399 are used, in six bands of 65.
3. A peak is a cell that is the maximum within ±6 frames and ±12 bins and at least 0.5 above its row's mean.
4. Each peak pairs with up to 8 later peaks 2 to 50 frames ahead (looking at most 39 peaks ahead). Key = `bin1 << 15 | bin2 << 6 | gap`.
5. Matching counts votes for each offset in 2-frame bins (ties go to the earliest). A match is confident only with at least 12 votes and at least 2.5 times the best rival bin more than 3 bins away.

## Placing Margins

1. **Pin the copy.** The listener's side fetches byte 0 with a Range request, without cookies, and keeps the address it resolved to and the total length. Playback swaps to that address so the bytes scanned are the bytes heard. If it fails, playback falls back to the original address once; a later resume pins again. The pinned address stays in memory: never in a packet, a log or a share link.
2. **Map time to bytes.** Only constant-bitrate MP3 is scanned (`MP3StreamLayout`): the ID3 tag is skipped, Xing/VBRI headers mean variable bitrate and stop the scan, and every fetched range is checked frame by frame.
3. **Search outward.** Each search is centred on the sender's time plus the shift of the nearest placed Margin (the one before it, else the one after), in windows of 20, 90 and 240 seconds either side. A window already searched for that Margin, give or take the 1 second guard at each end, is not read again.
4. **Agree before trusting.** A `clip` match must be confident, and when an `after` clip exists it must agree on the shift within 0.25 seconds; otherwise the next window is tried. Ads repeat across an episode, so one clip alone can match the wrong break.
5. **Budget.** At most 24 MB of range reads per item in one scan (64 KB prefix included), shared so that a Margin that can't be found doesn't use up the others' search (#7283):
   - First, each Margin in order gets the 20 second window and, on a miss, the 90 second one.
   - The 240 second window follows at once for a Margin right after a placed one (an advert probably came between them), while it leaves room for the 20 second search of every Margin not searched yet. It also follows while no earlier Margin is placed, or for the latest of three misses in a row, and then that room is counted only up to half the budget, so a long packet can still learn a shift of several minutes. Otherwise a Margin that isn't in this copy costs the 20 and 90 second windows (about 4 MB at 128 kbit/s), not all three (about 12 MB).
   - Then what is left goes to the windows held back: every narrower one before any wider one, first to last. A placement moves the later Margins' windows, so they get their 20 second search again at the new place.
6. **Go on, don't start over.** What a scan placed and searched is kept in memory for that copy (the same pinned address and length), also when the scan is cut short. The next session on that copy writes the placements at once and searches only what is left, with a budget of its own. Nothing is kept across an app restart or a page reload.

No scan on Low Data Mode or the web's Save-Data. Downloaded episodes keep today's placement and are not scanned.

## What the listener sees

A placed Margin plays at the placed time, and the copy-length note is hidden for it. A Margin that wasn't placed keeps the sender's time and today's wording. Equal file lengths are never taken as proof that two copies match. There are no new screens.

## Where the code is

- SessionKit: `LandmarkFingerprint.swift`, `MP3StreamLayout.swift`, `LandmarkStreamPlacer.swift` (placer, resampler, clip recorder), `LandmarkFingerprintModels.swift` (packet part); `SessionKitAudio/LandmarkAudioDecoder.swift`.
- App: `StreamedPodcastLandmarks.swift`, called from `Gate1AppModel+StreamedPodcastLandmarks.swift`.
- Web: `Web/src/shared/landmark/`, `Web/src/app/logic/pinned-copy.ts`, `landmark-record.ts`, `landmark-place.ts`, `Web/src/packet/landmarks.ts`.
