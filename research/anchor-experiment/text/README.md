# How many words anchor a Margin to the right place? (text half)

Measures whether a short run of copied words finds one place in a text, and the right place in a different copy of it.
A wrong placement is counted apart from "not found" and "ambiguous" everywhere. The numbers are in `results.json`;
`manifest.json` lists every document with its licence and revision. No text of the corpus is in this repository.

## Run it

    python3 -m venv VENV && VENV/bin/pip install numpy numba lxml mwparserfromhell     # and poppler's pdftotext
    VENV/bin/python fetch.py --work DIR               # about an hour: Wikipedia allows few requests
    VENV/bin/python test_core.py --work DIR --rule-check
    VENV/bin/python run.py features --work DIR        # about 30 minutes on 2 cores
    VENV/bin/python run.py score --work DIR           # a few minutes, writes results.json
    VENV/bin/python run.py show --work DIR --rule app # wrong placements side by side, to read by eye

`DIR` stays outside the repository. Fetching again takes today's Wikipedia revisions, so the numbers shift a little.

## Files

- `core.py`: a copy's words, the truth map between two copies, the placement primitives and the simulated damage. The
  app's rule is `Contracts/tools/quote_check.py`; `app_place` is a fast form of it, tested against it.
- `run.py`: the samples. Each quote is measured once, and the rules are scored from that table.
- `score.py`: the rules, the tuning and the intervals.
- `test_core.py`: an unchanged copy must give no wrong placement, a planted deletion must be absent, known edits must be
  recovered, and the fast app rule must agree with `quote_check.py`.

## What is real and what is simulated

Real: Wikipedia articles against their own revisions of about 3 months, 1 year and 3 years before; PLOS papers as web text
against the text `pdftotext` pulls from the PDF, both ways; pairs of Gutenberg files of one book.
Simulated, on top of the 1-year, web-to-PDF and book pairs: one word of the quote swapped, dropped or added; curly quote marks;
long words broken by a line-end hyphen (8% of words of 6 letters or more); misread letters (1% of characters).

## How truth is decided

Words of the two copies are lined up from long runs that occur once in each, then shorter runs between them. A passage
that moved whole still counts as there. A quote is **absent** when under half of its words are still in the other copy.
A placement is **right** when it overlaps the quote's own words, **near** when it lands within 30 words of them or in the
rewritten passage, and **wrong** otherwise. Where the map can't tell, the quote is left out and counted
(`left_out_uncertain`; `wrong_if_uncertain_are_wrong` gives the gloomiest reading).

Documents are split by a hash of their id, 30% TUNE and 70% TEST. Settings are picked on TUNE to maximise
right minus 20 times wrong, a cost fixed beforehand. Intervals resample whole documents.
The `layered` rule was added after a first look at TEST (its settings still come from TUNE), so its TEST numbers are less independent
than the others. The `_strict` forms use a cost of 200.

The map errs against the near-match rules: reading 40 TEST placements of `layered_strict` called wrong, 11 were right (contents
pages whose page numbers changed, paper titles); for the app's rule, 3 of 40.

Two Gutenberg files of one title can be different texts (old spelling, a revised edition). Those with under 90% of their words in
common are reported apart as `book-other-text` and left out of the totals.
