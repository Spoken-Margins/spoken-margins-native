A listener hears a set of numbered sources in order, each from its first line to its last. Some want a quick way through. At certain points an app says a one-line note aloud and offers to skip ahead. You judge those offers. Don't assume any is fair; some are not. Several may cover the same stretch with different notes: judge each on its own.

Read by running this again and again, one call at a time, never several in one command, never piped or cut:
python3 judge_part.py FOLDER JUDGE
Each call prints the next part of the sources, in full, about 24,000 characters. After the last part, the next call prints the offers. Every part served is logged. Read each part properly as it comes: you will need to know what was told earlier and what comes later. Do not open the source files, the offers or the log any other way until all parts are served; afterwards you may look back in the source files. If a part comes back cut short, stop and say so.

Each offer: source number, where the skip starts and ends (minutes, with the first and last words of what is skipped), and the note as spoken. Suppose the listener has heard everything before it, skips the stretch and hears the rest. What would they lose, that is nowhere earlier, nowhere later, and not in the note itself?
- "nothing": nothing worth knowing is lost.
- "small": a detail is lost (a number, a side remark) that doesn't change what they would understand or believe about the question.
- "matters": something is lost that would change their understanding: a main result, a caveat on a result, a contrary finding, a reason, an important event or piece of evidence.
"lost": exactly what, with at least 6 words copied from the skipped stretch, or null. "told": true if the note itself tells them that thing.

No web, no other files, no agents, no script that judges. Write a JSON list [{"id","verdict","lost","told"}] covering every offer to OUTPUT. Then tell me the counts per verdict, how many parts you were served, and anything you could not read or did not read properly.
