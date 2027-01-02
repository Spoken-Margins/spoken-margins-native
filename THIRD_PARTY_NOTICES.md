# Third-party notices

Spoken Margins itself is licensed under the GNU Affero General Public License, version 3 only, with an App Store permission ([NOTICE](NOTICE)). The components below keep their own licences.

This file is generated from [docs/legal/third-party-components.json](docs/legal/third-party-components.json) by `scripts/third_party_notices.py`, which fails when a dependency, bundled model or bundled folder has no entry. Do not edit it by hand.

## Ships in the app

These are compiled into or packaged with the app, and some are also stored in this repository.

### ONNX Runtime 1.24.2, through onnxruntime-swift-package-manager 1.24.3

- Licence: MIT
- From: Microsoft Corporation
- Source: <https://github.com/Spoken-Margins/onnxruntime-swift-package-manager>
- Where: `Packages/SessionKit/Package.swift`
- Licence text: [ONNXRUNTIME_MIT.txt](App/SpokenMarginsApp/Resources/Supertonic/licenses/ONNXRUNTIME_MIT.txt), [ONNXRUNTIME_THIRD_PARTY_NOTICES.txt](App/SpokenMarginsApp/Resources/Supertonic/licenses/ONNXRUNTIME_THIRD_PARTY_NOTICES.txt), [onnxruntime-mit.txt](Contracts/voice-models/licenses/onnxruntime-mit.txt)

Runs the voice models on the phone. ONNX Runtime's own third-party components (MIT, BSD, Apache-2.0, zlib, Boost, ISC, public domain and MPL-2.0 for Eigen) are listed in the second file. Built from a copy in the Spoken-Margins organization, because Microsoft's original repository (github.com/microsoft/onnxruntime-swift-package-manager) returned 404 on 2026-11-18 (#4512). The copy's tag 1.24.3 is upstream 1.24.2 with one change: its two ONNX Runtime 1.24.2 archives download from that copy's 1.24.3 release instead of download.onnxruntime.ai, whose certificate was first seen failing on 2026-11-21 (#4913). The archives are byte for byte the published ones; their checksums are unchanged.

### ZIPFoundation 0.9.21

- Licence: MIT
- From: Thomas Zoechling
- Source: <https://github.com/weichsel/ZIPFoundation>
- Licence text: [ZIPFoundation-LICENSE.txt](App/SpokenMarginsApp/Resources/Legal/ZIPFoundation-LICENSE.txt)

Reads and writes .spokenmargins packets.

### Defuddle 0.19.5

- Licence: MIT
- From: Steph Ango
- Source: <https://github.com/kepano/defuddle>
- Where: `App/SharedResources/browserTextCapture.js`, `App/SharedResources/Defuddle-LICENSE.txt`, `App/SharedResources/BundledJavaScript-NOTICES.txt`, `App/SpokenMarginsShareExtension/Resources`
- Licence text: [Defuddle-LICENSE.txt](App/SharedResources/Defuddle-LICENSE.txt)

Reads web pages. Compiled into browserTextCapture.js and SourceLinkPreprocessor.js for the app, the Safari extension and the Share extension. The Share extension carries identical copies of the two notice files (checked).

### React 19.3.1

- Licence: MIT
- From: Meta Platforms, Inc. and affiliates
- Source: <https://github.com/facebook/react>
- Where: `Web`
- Licence text: <https://github.com/facebook/react/blob/main/LICENSE>

Ships in the web app (Web/), compiled by Vite into the JavaScript that the page serves to browsers. Not in the iOS app. Listed in Web/package.json; the web app tools entry claims that manifest.

### React DOM 19.3.1

- Licence: MIT
- From: Meta Platforms, Inc. and affiliates
- Source: <https://github.com/facebook/react>
- Where: `Web`
- Licence text: <https://github.com/facebook/react/blob/main/LICENSE>

Ships in the web app (Web/), compiled by Vite into the JavaScript that the page serves to browsers. Not in the iOS app. Listed in Web/package.json.

### scheduler 0.28.0

- Licence: MIT
- From: Meta Platforms, Inc. and affiliates
- Source: <https://github.com/facebook/react>
- Where: `Web`
- Licence text: <https://github.com/facebook/react/blob/main/LICENSE>

Ships in the web app (Web/), compiled by Vite into the JavaScript that the page serves to browsers. Not in the iOS app. React DOM depends on it (Web/package-lock.json); Web/package.json does not list it itself.

### Transformers.js (@huggingface/transformers) 4.3.1

- Licence: Apache-2.0
- From: Hugging Face
- Source: <https://github.com/huggingface/transformers.js>
- Where: `Web`
- Licence text: <https://github.com/huggingface/transformers.js/blob/main/LICENSE>

Ships in the web app (Web/) only after the listener turns on writing out voice Margins: Vite compiles it into the transcription worker (src/transcribe/worker.ts), which the page loads on that yes. Not in the iOS app. Runs the speech model. Listed in Web/package.json. npm also installs its Node-only dependencies, onnxruntime-node 1.30.0 (MIT) and sharp 0.35.5 (Apache-2.0), which the web build never imports and the page never ships.

### @huggingface/jinja and @huggingface/tokenizers 0.5.11 and 0.2.0

- Licence: MIT (@huggingface/jinja); Apache-2.0 (@huggingface/tokenizers)
- From: Hugging Face
- Source: <https://github.com/huggingface/huggingface.js>
- Where: `Web`
- Licence text: <https://github.com/huggingface/huggingface.js/blob/main/LICENSE>

Ships in the web app (Web/) only after the listener turns on writing out voice Margins: Vite compiles it into the transcription worker (src/transcribe/worker.ts), which the page loads on that yes. Not in the iOS app. Transformers.js depends on them (Web/package-lock.json) to read the model's tokenizer; @huggingface/tokenizers' licence is at https://github.com/huggingface/tokenizers.js/blob/main/LICENSE.

### ONNX Runtime Web (onnxruntime-web, with onnxruntime-common) 1.31.0-dev.20260914-8d85527a0

- Licence: MIT
- From: Microsoft Corporation
- Source: <https://github.com/microsoft/onnxruntime>
- Where: `Web`
- Licence text: <https://github.com/microsoft/onnxruntime/blob/main/LICENSE>

Ships in the web app (Web/) only after the listener turns on writing out voice Margins: Vite compiles it into the transcription worker (src/transcribe/worker.ts), which the page loads on that yes. Not in the iOS app. Its WebAssembly build (ort-wasm-simd-threaded.asyncify.wasm, about 27 MB) is served from the app's own site, kept out of the offline app shell, and stored with the model once transcription is on. ONNX Runtime's own third-party components are listed at https://github.com/microsoft/onnxruntime/blob/main/ThirdPartyNotices.txt. Its npm dependencies, which may be compiled in, are flatbuffers 25.9.23 (Apache-2.0, Google), guid-typescript 1.0.9 (ISC), long 5.3.2 (Apache-2.0, Daniel Wirtz), platform 1.3.6 (MIT, Benjamin Tan and John-David Dalton) and protobufjs 7.6.6 with its @protobufjs helpers (BSD-3-Clause, Daniel Wirtz).

### turndown 7.2.4

- Licence: MIT
- From: Dom Christie
- Source: <https://github.com/mixmark-io/turndown>
- Licence text: [BundledJavaScript-NOTICES.txt](App/SharedResources/BundledJavaScript-NOTICES.txt)

Compiled into Defuddle's bundle.

### temml 0.13.3

- Licence: MIT
- From: Ron Kok
- Source: <https://github.com/ronkok/Temml>
- Licence text: [BundledJavaScript-NOTICES.txt](App/SharedResources/BundledJavaScript-NOTICES.txt)

Compiled into Defuddle's bundle.

### mathml-to-latex 1.8.0

- Licence: MIT
- From: Alexandre Nunes
- Source: <https://github.com/asnunes/mathml-to-latex>
- Licence text: [BundledJavaScript-NOTICES.txt](App/SharedResources/BundledJavaScript-NOTICES.txt)

Compiled into Defuddle's bundle.

### @xmldom/xmldom 0.9.12

- Licence: MIT
- From: Christopher J. Brody and contributors
- Source: <https://github.com/xmldom/xmldom>
- Licence text: [BundledJavaScript-NOTICES.txt](App/SharedResources/BundledJavaScript-NOTICES.txt)

Compiled into Defuddle's bundle.

### Kitten fallback voice (KittenTTS nano model and the Jasper voice style) 0.8 (fp32)

- Licence: Apache-2.0
- From: KittenML
- Source: <https://huggingface.co/KittenML/kitten-tts-nano-0.8-fp32>
- Where: `App/SpokenMarginsApp/Resources/Kitten`
- Licence text: [NOTICES.txt](App/SpokenMarginsApp/Resources/Kitten/NOTICES.txt), [apache-2-0.txt](Contracts/voice-models/licenses/apache-2-0.txt)

The voice that stays in the app. About 62 MB with the inputs below. The same folder holds the misaki 0.9.4 pronunciation lexicon (hexgrad, Apache-2.0), the g2p_en 2.1.0 letter-to-sound weights (Kyubyong Park and Jongseok Kim, Apache-2.0) and the CMU Pronouncing Dictionary (Carnegie Mellon University, BSD-style, CMUdict-LICENSE.txt). No GPL code or data; espeak-ng is not used.

### CMU Pronouncing Dictionary

- Licence: BSD-style (Carnegie Mellon University)
- From: Carnegie Mellon University
- Source: <http://www.speech.cs.cmu.edu/cgi-bin/cmudict>
- Licence text: [CMUdict-LICENSE.txt](App/SpokenMarginsApp/Resources/Kitten/CMUdict-LICENSE.txt), [cmudict.txt](Contracts/voice-models/licenses/cmudict.txt)

Part of the Kitten voice's pronunciations.

### Supertonic Swift inference code

- Licence: MIT
- From: Supertone Inc.
- Source: <https://github.com/supertone-inc/supertonic>
- Where: `Packages/SessionKit/Sources/SessionKitSupertonic/SupertonicRuntime.swift`
- Licence text: [SUPERTONIC_CODE_MIT.txt](App/SpokenMarginsApp/Resources/Supertonic/licenses/SUPERTONIC_CODE_MIT.txt), [supertonic-code-mit.txt](Contracts/voice-models/licenses/supertonic-code-mit.txt)

SupertonicRuntime.swift is adapted from Supertone's Swift example; its header says so.

### Gradium ptts (PhononTTS Swift package and its compiled PhononCore) 0.4.2

- Licence: MIT OR Apache-2.0 (used under Apache-2.0)
- From: Gradium
- Source: <https://github.com/gradium-ai/xn-ptts>
- Where: `project.yml`, `scripts/phonon-core-source-check.sh`, `scripts/welcome-render`
- Licence text: [xn-ptts-apache-2-0.txt](Contracts/voice-models/licenses/xn-ptts-apache-2-0.txt)

Runs the downloadable Phonon voice (#2704). Swift Package Manager fetches tag v0.4.2 (cc0c32bc), whose manifest pins Gradium's compiled PhononCore.xcframework.zip by SHA-256. The Rust core links about 150 crates on iOS, all MIT, Apache-2.0, BSD, ISC, Zlib, Unicode-3.0, Unlicense or BSL-1.0 (dual with Apache); none is GPL-family or MPL. scripts/phonon-core-source-check.sh builds the core from the tagged source and checks the release library links the same crates.

### The welcome piece, read by Phonon's Alfie voice

- Licence: Apache-2.0 (Phonon 31M model and voices); Mimi codec credited under CC-BY-4.0
- From: Gradium; Mimi codec by Kyutai
- Source: <https://github.com/gradium-ai/xn-ptts/releases/tag/v0.4.2>
- Where: `App/SpokenMarginsApp/Resources/Welcome`
- Licence text: [xn-ptts-apache-2-0.txt](Contracts/voice-models/licenses/xn-ptts-apache-2-0.txt), [cc-by-4-0.txt](Contracts/voice-models/licenses/cc-by-4-0.txt), [NOTICE.txt](Contracts/voice-models/content/phonon-31m-en/licenses/NOTICE.txt)

Audio only, no model file: scripts/render-welcome-piece.sh speaks our own script (welcome-piece.md) with the Phonon 31M bundle above and its Alfie voice on the Mac, and the app ships the result as welcome-piece.m4a (#4712). The text, chapter marks and manifest beside it are ours.

### kokoro-coreml (its KokoroPipeline Swift library) e8bf3d4e80d7dd30ed58e343c1527fad09cc9d1f

- Licence: Apache-2.0
- From: Matt Mireles
- Source: <https://github.com/mattmireles/kokoro-coreml>
- Where: `App/SpokenMarginsApp/Resources/Kokoro`
- Licence text: [Kokoro-NOTICES.txt](App/SpokenMarginsApp/Resources/Kokoro/Kokoro-NOTICES.txt), [apache-2-0.txt](Contracts/voice-models/licenses/apache-2-0.txt)

Runs the downloadable Kokoro voice's Core ML stages on the Neural Engine and CPU (#2705). Only the KokoroPipeline product is linked; the text front end reads misaki's gold and silver dictionaries first (hexgrad, Apache-2.0, downloaded with the voice) and falls back to the bundled Kitten voice's, respelled with misaki's espeak table.

### Sample paper: "Ten simple rules for reading a scientific paper"

- Licence: CC-BY-4.0
- From: Maureen A. Carey, Kevin L. Steiner and William A. Petri Jr, PLOS Computational Biology 16(7): e1008032, 2020
- Source: <https://doi.org/10.1371/journal.pcbi.1008032>
- Where: `App/SpokenMarginsApp/Resources/SamplePaper`
- Licence text: [SAMPLE_PAPER_LICENSE.txt](App/SpokenMarginsApp/Resources/SamplePaper/SAMPLE_PAPER_LICENSE.txt), <https://creativecommons.org/licenses/by/4.0/>

The publisher's PDF, unchanged, offered as "Try a sample paper" on the first-run document sheet (#5603).

### Swift runtime and Foundation for Android 6.4.4

- Licence: Apache-2.0 WITH Swift-exception
- From: The Swift project authors
- Source: <https://github.com/swiftlang/swift>
- Where: `Android/bridge/Package.swift`
- Licence text: <https://www.swift.org/LICENSE.txt>

Linked into the Android app with the domain code from Packages/SessionKit. Its Foundation includes parts of ICU, libxml2 and curl under their own licences.

### SQLite 3.54.1

- Licence: blessing (public domain)
- From: D. Richard Hipp and contributors
- Source: <https://www.sqlite.org>
- Where: `Android/scripts/setup.sh`
- Licence text: <https://www.sqlite.org/copyright.html>

Compiled into the Android app only, because Android gives apps no SQLite library. Android/scripts/setup.sh takes the source from the better-sqlite3 13.2.0 npm package and checks its hash.

### Android app libraries (AndroidX, Kotlin, OkHttp, jsoup, PdfBox-Android, ONNX Runtime) see Android/gradle/libs.versions.toml

- Licence: Apache-2.0 and MIT
- From: Google, JetBrains, Square, Jonathan Hedley, Tom Roush, Microsoft and their contributors
- Source: <https://maven.google.com>
- Where: `Android/gradle`
- Licence text: <https://www.apache.org/licenses/LICENSE-2.0>

jsoup and ONNX Runtime are MIT; the rest are Apache-2.0. JUnit (EPL-1.0) and Robolectric (MIT) are used in tests and don't ship.

## Downloaded, not distributed here

Fetched on request. They are not in this repository or in the app. Where the voice catalog (#1818) publishes the current address and licence text, it is the reference.

### Moonshine Tiny speech-to-text model (English, ONNX, 8-bit) onnx-community/moonshine-tiny-ONNX at a6da1241cd305dcd64eab1edbd615f2bb9aabb95

- Licence: MIT
- From: Useful Sensors (Moonshine AI); ONNX conversion by the onnx-community organisation on Hugging Face
- Source: <https://huggingface.co/onnx-community/moonshine-tiny-ONNX>
- Where: `Web/src/transcribe/catalog.ts`
- Licence text: <https://github.com/moonshine-ai/moonshine/blob/main/LICENSE>

Downloaded, not in the app or this repository: the web app fetches it from Hugging Face at the pinned revision, about 32 MB, only after the listener turns on writing out voice Margins, and keeps it in the browser until they remove it. The model card at that revision and the base model (UsefulSensors/moonshine-tiny) both say MIT.

### Supertonic 3 model and preset voice styles (INT8)

- Licence: BigScience Open RAIL-M
- From: Supertone Inc.; INT8 conversion by the k2-fsa sherpa-onnx project
- Source: <https://huggingface.co/Supertone/supertonic-3>
- Where: `App/SpokenMarginsApp/Resources/Supertonic`, `Contracts/voice-models/licenses`
- Licence text: [SUPERTONIC_MODEL_OPENRAIL-M.txt](App/SpokenMarginsApp/Resources/Supertonic/licenses/SUPERTONIC_MODEL_OPENRAIL-M.txt), [SHERPA_ONNX_APACHE-2.0.txt](App/SpokenMarginsApp/Resources/Supertonic/licenses/SHERPA_ONNX_APACHE-2.0.txt), [THIRD_PARTY_NOTICES.txt](App/SpokenMarginsApp/Resources/Supertonic/licenses/THIRD_PARTY_NOTICES.txt), [supertonic-model-openrail-m.txt](Contracts/voice-models/licenses/supertonic-model-openrail-m.txt), [apache-2-0.txt](Contracts/voice-models/licenses/apache-2-0.txt)

Downloaded, not in the app or this repository since #1820: Settings › Voices fetches it from the voice catalog, each file pinned by sha256 in Contracts/voice-models/sources.json. The app keeps only the licence texts and the modification notice (App/SpokenMarginsApp/Resources/Supertonic) and the catalog's licence copies (Contracts/voice-models/licenses). The graphs are modified, quantized derivatives of Supertone's model; the sherpa-onnx conversion is Apache-2.0. The licence's use restrictions are part of the app's Terms of Use.

### Kyutai Pocket TTS voice

- Licence: CC-BY-4.0 (weights, ONNX export and the alba voice); MIT (Kyutai's code)
- From: Kyutai
- Source: <https://huggingface.co/kyutai/pocket-tts>
- Where: `Packages/SessionKit/Sources/SessionKitPocket`
- Licence text: [cc-by-4.0-pocket-tts.txt](Contracts/voice-models/licenses/cc-by-4.0-pocket-tts.txt), <https://huggingface.co/kyutai/pocket-tts>

Downloaded, not distributed here. No Pocket TTS model or voice file is in this repository or the app, and the app doesn't link its runtime yet. The repository holds only our own runtime code and a tokenizer test fixture. The research harness fetches the int8 ONNX export (KevinAHM/pocket-tts-onnx) and alba's voice state (kyutai/pocket-tts-without-voice-cloning), both CC BY 4.0, so the voice needs an attribution line where it is offered. The voice catalog (#1818) will carry the current download address and licence text. The MIT code licence is recorded in research/C2/README.md; the licence texts are on the model page. Details: research/C2/pocket/README.md.

### Phonon 31M (English) Core ML bundle and voices

- Licence: Apache-2.0; Mimi codec credited under CC-BY-4.0
- From: Gradium; Mimi codec by Kyutai
- Source: <https://github.com/gradium-ai/xn-ptts/releases/tag/v0.4.2>
- Where: `Contracts/voice-models/content/phonon-31m-en`
- Licence text: [xn-ptts-apache-2-0.txt](Contracts/voice-models/licenses/xn-ptts-apache-2-0.txt), [cc-by-4-0.txt](Contracts/voice-models/licenses/cc-by-4-0.txt), [NOTICE.txt](Contracts/voice-models/content/phonon-31m-en/licenses/NOTICE.txt)

Downloaded, not in the app or this repository: Settings › Voices takes 38 files from Gradium's phonon-31m-en-coreml.zip release asset, pinned by sha256 in Contracts/voice-models/sources.json. Exported from gradium/phonon-31m-en and gradium/phonon-voices (Apache-2.0). No 40M (CC BY-NC) file is used.

### Kokoro-82M voice (Core ML build) and its 28 English voices HF mattmireles/kokoro-coreml@0c1d78b47d19f39be6bc0cf0d07316822ae879d4

- Licence: Apache-2.0
- From: hexgrad (Core ML build by Matt Mireles)
- Source: <https://huggingface.co/mattmireles/kokoro-coreml>
- Licence text: [NOTICE.txt](Contracts/voice-models/content/kokoro-82m/licenses/NOTICE.txt), [apache-2-0.txt](Contracts/voice-models/licenses/apache-2-0.txt)

Downloaded from Settings › Voices, each file pinned by SHA-256 (about 402 MB). It includes misaki's us_gold.json and us_silver.json (hexgrad, Apache-2.0, github.com/hexgrad/misaki commit e820629b), pinned by hash. The NOTICE carries the Kokoro card's CC BY training-data credit (Koniwa tnc, CC BY 3.0; SIWIS, CC BY 4.0).

### Kokoro-82M voice (ONNX, 8-bit weights) and misaki's English dictionaries onnx-community/Kokoro-82M-v1.0-ONNX at 1939ad2a8e416c0acfeecc08a694d14ef25f2231

- Licence: Apache-2.0
- From: hexgrad; ONNX build by the onnx-community organisation on Hugging Face
- Source: <https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX>
- Where: `Android/core/voices/src/main/assets`
- Licence text: <https://www.apache.org/licenses/LICENSE-2.0>

Downloaded by the Android app only, when the listener asks, each file pinned by sha256 in android-voices.json. misaki's us_gold.json and us_silver.json (hexgrad, Apache-2.0) come with it.

## Build, test and research tools

Used to build, test or research. None of them ships in the app.

### swift-crypto 3.15.1

- Licence: Apache-2.0
- From: Apple Inc. and the SwiftCrypto project authors
- Source: <https://github.com/apple/swift-crypto>
- Licence text: <https://github.com/apple/swift-crypto/blob/main/LICENSE.txt>

Replaces CryptoKit when SessionKit's tests build on Linux. Never part of the app. SwiftPM may also fetch swift-crypto's own dependencies there (for example swift-asn1, Apache-2.0); they are build-time only.

### esbuild 0.28.1

- Licence: MIT
- From: Evan Wallace
- Source: <https://github.com/evanw/esbuild>
- Where: `Tools/BrowserExtraction`
- Licence text: <https://github.com/evanw/esbuild/blob/main/LICENSE.md>

Builds the page-reading scripts. Not shipped.

### linkedom 0.18.13

- Licence: ISC
- From: Andrea Giammarchi
- Source: <https://github.com/WebReflection/linkedom>
- Where: `Tools/BrowserExtraction`
- Licence text: <https://github.com/WebReflection/linkedom/blob/main/LICENSE>

Stands in for a browser page in the page-reading tests. Not shipped.

### Linux app check dependencies (SwiftPM)

- Licence: MIT (OpenCombine, ZIPFoundation); Apache-2.0 (swift-crypto, swift-asn1)
- From: Their authors
- Where: `LinuxApp`

LinuxApp/Deps names what the app's code needs to compile on Linux (#7291, on trial): OpenCombine 0.14.0 (MIT) stands in for Combine, beside ZIPFoundation and swift-crypto, which have entries of their own. SwiftPM fetches them on the machine that runs the check. None of it ships in the app.

### Web app build and test tools (npm)

- Licence: MIT (Vite, @vitejs/plugin-react, @types/node, @types/react, @types/react-dom); Apache-2.0 (TypeScript, Playwright); MPL-2.0 (axe-core)
- From: Their authors
- Where: `Web`

Web/package.json's devDependencies, installed by npm from Web/package-lock.json and never copied into this repository: Vite 8.3.5 (MIT, VoidZero Inc. and Vite contributors) and @vitejs/plugin-react 6.1.2 (MIT) build the page; TypeScript 5.9.3 (Apache-2.0, Microsoft) and the @types/node 24.19.2, @types/react 19.3.0 and @types/react-dom 19.3.0 type packages (MIT, DefinitelyTyped) check it; @playwright/test 1.64.1 (Apache-2.0, Microsoft) runs its journey tests. axe-core 4.14.1 (MPL-2.0, Deque Systems) runs the on-demand accessibility scan (Web/e2e/a11y/). What the page itself ships is in the React, React DOM and scheduler entries.

### jsonschema (Python) 4.26.0

- Licence: MIT
- From: Julian Berman
- Source: <https://github.com/python-jsonschema/jsonschema>
- Where: `scripts`
- Licence text: <https://github.com/python-jsonschema/jsonschema/blob/main/COPYING>

Checks the repository's JSON contracts. Installed from requirements-dev.txt with its format-nongpl extra, which pulls in further small validator packages (for example idna, webcolors, jsonpointer, referencing); all are build-time only and none ships.

### PyYAML (Python) 6.0.2

- Licence: MIT
- From: Kirill Simonov and the PyYAML contributors
- Source: <https://github.com/yaml/pyyaml>
- Where: `scripts`
- Licence text: <https://github.com/yaml/pyyaml/blob/main/LICENSE>

Parses the workflow files in scripts/tests/test_workflow_files.py. Installed from requirements-dev.txt; build-time only and none ships.

### lxml (Python) 6.1.3

- Licence: BSD-3-Clause
- From: lxml developers
- Source: <https://github.com/lxml/lxml>
- Where: `research/C1/tools`
- Licence text: <https://github.com/lxml/lxml/blob/master/doc/licenses/BSD.txt>

Parses HTML in the research ground-truth tests (research/C1/tools). Installed from requirements-dev.txt so the hosted research step really runs them (#2596); build-time only and none ships.

### regex (Python) 2025.9.18

- Licence: Apache-2.0 AND CNRI-Python
- From: Matthew Barnett
- Source: <https://github.com/mrabarnett/mrab-regex>
- Where: `research/C1/tools`
- Licence text: <https://raw.githubusercontent.com/mrabarnett/mrab-regex/hg/LICENSE.txt>

Used by research/C1/tools/marker_diff.py to count characters the way Swift does. Installed from requirements-dev.txt so the hosted research step really runs test_marker_diff (#4320); build-time only and none ships.

### Design prototypes' npm packages

- Licence: Each package's own licence, installed by npm
- From: Their authors
- Where: `Design`

Design/UXProposal20260909 is a web prototype. Its packages are listed in its package.json and installed on request; none are copied into this repository or the app.

### Research harness dependencies (Python, Swift, Go)

- Licence: Each package's own licence, installed by the developer
- From: Their authors
- Where: `research`

The voice and PDF experiments under research/ install packages such as onnxruntime, pocket-tts, kokoro-onnx, piper-tts, pymupdf and pdfminer.six from public registries when run. Nothing is copied here and nothing ships in the app. The Go bridge server in research/B4/server has no outside module. If one is added, this entry must name it.

### MisakiSwift

- Licence: Apache-2.0
- From: Matt Mireles
- Source: <https://github.com/mattmireles/MisakiSwift>
- Licence text: <https://github.com/mattmireles/MisakiSwift>

Resolved by SwiftPM only because kokoro-coreml's manifest names it for its KokoroTTS product, which Spoken Margins does not link. Never built into or shipped with the app (#2705).

### MLX Swift

- Licence: MIT
- From: Apple Inc.
- Source: <https://github.com/ml-explore/mlx-swift>
- Licence text: <https://github.com/ml-explore/mlx-swift>

Resolved by SwiftPM only because kokoro-coreml's manifest names it for its KokoroTTS product, which Spoken Margins does not link. Never built into or shipped with the app (#2705).

### MLXUtilsLibrary

- Licence: Apache-2.0
- From: mlalma
- Source: <https://github.com/mlalma/MLXUtilsLibrary>
- Licence text: <https://github.com/mlalma/MLXUtilsLibrary>

Resolved by SwiftPM only because kokoro-coreml's manifest names it for its KokoroTTS product, which Spoken Margins does not link. Never built into or shipped with the app (#2705).

### Swift Numerics

- Licence: Apache-2.0
- From: Apple Inc.
- Source: <https://github.com/apple/swift-numerics>
- Licence text: <https://github.com/apple/swift-numerics>

Resolved by SwiftPM only because kokoro-coreml's manifest names it for its KokoroTTS product, which Spoken Margins does not link. Never built into or shipped with the app (#2705).

## Third-party content in the repository

Data and text captured from other people's work. This project does not license it; the rights stay with their owners.

### Test recording: 11 seconds of President Kennedy's 1961 inaugural address

- Licence: Public domain (a work of the US government)
- From: John F. Kennedy, 1961; clip as published in Hugging Face's transformers.js-docs dataset
- Source: <https://huggingface.co/datasets/Xenova/transformers.js-docs/blob/main/jfk.wav>
- Where: `Web/e2e/audio/ask-not-16k.wav`

Test data only: Chrome's fake microphone plays it in Web/e2e/transcribe.spec.ts. Not shipped in the web app or the iOS app.

### Starter podcast catalog and recorded feed heads

- Licence: Not licensed by this project: each publisher's rights apply
- From: Show names, descriptions and artwork belong to their publishers
- Source: <Each show's own podcast feed, listed in research/B1/shows.json>
- Where: `Site/onboarding/catalog`, `research/B1/recorded`

A hand-picked list of shows. Each show's title, author, description, website and artwork link are read from that show's own feed (#1732), and no artwork link points at Apple's servers. research/B1/recorded holds the feed heads (the text before the first episode) that research/B1/build_catalog.py read, so the list can be rebuilt offline.

### Test fixtures and traces saved from public feeds and pages

- Licence: Not licensed by this project: copyright stays with each publisher
- From: Podcast and website publishers
- Where: `Contracts/fixtures`, `Contracts/traces`, `fixtures`, `traces`, `App/TestFixtures`, `Packages/SessionKit/Tests/SessionKitTests/Fixtures`

Some of these are saved copies of feeds, pages, OPML and search responses, kept so tests can replay them; the rest are written for the tests. The saved copies keep feed metadata (show and post titles, authors, links) but no third-party article body: every article body, transcript and page body in them is placeholder text written for the tests, shaped like the original (#1994). Only Contracts/fixtures/items, Contracts/fixtures/maps and Contracts/fixtures/capabilities ship in the app, for first-run seeding and its test hooks; they are written for the tests and name only example addresses. The saved feeds, search responses and traces stay in the repository and are not bundled (#3075): scripts/third_party_notices.py fails if an app target bundles a Contracts/fixtures or Contracts/traces path no app source reads. The public-source audit (#1383) prunes or confirms the rest.
