# Can a podcast Margin be placed by hearing only small parts? (audio half)

Places Margins from one copy of an episode in another copy with other adverts, trims and encodings. A wrong placement, and a
placement of a moment the copy doesn't have (`false`), are counted apart from "not found". The numbers are in
`results.json`; `manifest.json` names every episode with its page and licence. No audio or transcript is in this repository.

## Run it

    python3 -m venv VENV && VENV/bin/pip install numpy requests feedparser faster-whisper     # and ffmpeg, and Swift 6
    VENV/bin/python fetch.py DIR                     # about 21 hours of episodes
    VENV/bin/python asr.py DIR truth && VENV/bin/python asr.py DIR heard
    VENV/bin/python build.py DIR                     # adverts and the changed copies, as MP3s
    swift build -c release --package-path swift-tool --scratch-path BUILD     # the app's own matching code, by symlink
    ANCHORTOOL=BUILD/release/anchortool VENV/bin/python run.py DIR sparse test     # one experiment; see run.py's header
    VENV/bin/python summary.py DIR > results.json
    VENV/bin/python test_audio.py

## The copies

- `host`: the other host's real file (NASA's own site against Megaphone; Hacker Public Radio's MP3 against its OGG).
- `light`: an advert before, one or two breaks inside, one after. 64 kbps.
- `heavy`: adverts that repeat, a trimmed start, a passage cut out, a 20 s teaser that plays a later moment first. 48 kbps, 8 dB quieter.
- `wrong`: a different episode of the same show. Nothing may be placed.

Adverts are short clips of other episodes, so they are speech and not real advertising. For `light` and `heavy` the sender's copy has
adverts of its own. `host` is the only real difference between copies; for the seven Curious Universe episodes it is a steady 12.6 s.

## The methods

- `hear the spot` (`sparse.py`, `place`): guess a time, hear 15 s there, line the words up with the published transcript, correct the
  guess, repeat up to 12 times. A place is given only when the words on both sides of the Margin were heard.
- `infer between` (`infer`): the idea as first said. Hear the start, middle and end, then more where the shift changes, and
  work out the Margin's time without hearing it.
- `app landmarks`, `app search`, `app spot check`: the app's `LandmarkStreamPlacer`, `QuoteSearchPlan` with `QuoteHeardMatch`, and
  `SpotCheckAligner`. The spot check times a transcript; it is **not** how the app places a friend's Margin.
- `exact`: the quote's words, exactly as published, in a full transcript of the listener's copy.

## How truth is decided

The published words are lined up with a full base.en pass of the source audio, and each copy is built from a known plan. An
independent check found 64 of 64 sampled Margins where the plan says, by correlating the sound (off by the encoder's 0.025 s).
`right` is within 2 s, `near` within 5 s. Intervals resample whole episodes.

## Read the numbers with these in mind

- `audio=quick` (the default) cuts the heard words from a full tiny.en pass instead of transcribing each small window of the changed
  MP3. Rows named `audio_real` transcribe the MP3 itself with base.en.
- Margins sit only where the published words and the recognised words agree for most of the 38 words around; about 15% of places are left out. That favours every method that uses words.
- Landmark rows without `one_1` send a whole episode's Margins in one scan on one 24 MB budget, **as the app does**. On `heavy` the
  budget ran out in all 27 episodes, so half the Margins were never looked for (#7283). With `one_1` each Margin has its own budget.
  `budget.py` repeats the `light` copies at 128 kbps: the budget ran out in 7 of 27 episodes and 300 of 324 Margins were placed.
- The landmark code needs constant-bitrate MP3, and every copy here was made that way.
- Rows named `text_whole` give the method the whole page or book. All other rows give it only the part this recording reads,
  which for LibriVox is one chapter of a book and a help no phone would have.
- "Moment cut out" goes by the Margin's first word. In some of those cases the rest of the quote is still there at the edge of the cut.
- The two `false` placements of `hear the spot` in a `wrong` episode are shared audio (the show's intro and a repeated clip): the words really are there.
- Settings were picked on 11 episodes (`tune.py`). No setting tried there placed anything wrongly, so tuning could not weigh wrong against not found.
- Seconds of speech-to-text are for a 4-core container, not a phone.
- On the changed MP3s (`audio_real`), only `hear the spot` and `infer between` were run. The app's search and spot check were run on stored words only.
