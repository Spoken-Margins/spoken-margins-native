# Research flow prototype (#5872)

A listener asks their own AI about a topic. The AI gathers openly licensed primary sources, leaves stops on the sources' own words, says what each adds and what repeats, and the list arrives in Spoken Margins. This folder runs that whole path off the phone with the app's real code wherever it has some, so each step can be measured. It is a prototype: nothing here ships, and no packet or list format changed.

| File | What it does | Real or stand-in |
|---|---|---|
| `read_page.mjs` | Reads a page with the app's own capture script | The app's script, in Chromium instead of WebKit |
| `appcheck/` | Prints the shipped prompt, imports a page, lands a list, opens a packet, and (`open`) takes in by itself what the AI left in a folder | The app's Swift code, on a host; `FolderLanding.swift` is the new step |
| `margins_research.py` | Helper tools for the AI, as an MCP server or from a shell: search, open, find repeats, check, save to the Quick Folder | New. The server was driven by the official MCP client library, not yet inside a chat app |
| `measure.py` | Scores an AI's reply: links the app can read, quotes it finds | New |
| `quote_length.py` | How many words a quote needs | New |
| `narrate.py`, `place_stops.py`, `make_packets.ts` | A computer voice reads each source; each stop becomes a Margin at that second; one packet per source | The web app's own packet writer and reader; the voice is a stand-in |
| `folder_check.py` | Puts awkward files in the folder and checks what comes in | New |
| `judge_part.py`, `judge.md` | Hands a judge every source, a part at a time, and logs what was handed over, before it sees the offers to skip | New |
| `order_page.py`, `play_in_web.mjs` | The listening order, then the real web player through a local link server | The order page is a mock |

## Run it

```
(cd appcheck && swift build)
python3 margins_research.py tools
appcheck/.build/debug/appcheck prompt "Is listening as good as reading?" basics longWeekend    # give this to an AI
python3 measure.py reply.txt work/
python3 narrate.py work/ <url> voice.onnx audio/          # piper-tts; the voice used is en_US-ljspeech-medium
python3 place_stops.py reply.txt work/ audio/ placed.json
node make_packets.ts placed.json packets/ https://narration.example
appcheck/.build/debug/appcheck packet packets/*
```

Then build `research/B4/server` and the web app, start both (`Web/e2e/link-real-server.spec.ts` shows how), make a link per packet with `Web/src/cli/make-share-link.ts --server http://127.0.0.1:8899`, and run `order_page.py` and `PLACED=placed.json node play_in_web.mjs`.

The folder route: `MARGINS_QUICK_FOLDER=folder/` makes the AI's `save_list` leave its list there; `appcheck open folder/ library/` is the app opening, and `appcheck play library/ <link> work/` is the listener pressing Play on one page. `python3 folder_check.py packets/` runs the awkward cases.

To judge the offers to skip: a folder with the sources as `1.txt`, `2.txt` and the offers as `offers.json` (id, source, from and to minutes, first and last words, note), then a fresh AI per judge with `judge.md`. Two judges that were only told to read everything said they had, and had used less than half the tokens it takes; hence the log. Mix in false offers: a judge that doesn't catch them isn't reading.

`example/` holds what two runs ended with. Six papers on listening: `course.json` and its map of what repeats, `repeats.json`. Eighteen sources on cholera, 1849 to 2024, twelve hours: `cholera.json`, and every offer to skip with two judges' verdicts, before and after the correction, `cholera-skips-judged.json`. Quotes are from CC BY papers and from works whose copyright has ended, credited by link.
