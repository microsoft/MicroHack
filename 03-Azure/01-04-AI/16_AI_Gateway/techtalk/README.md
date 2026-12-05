# Tech talk: Caldova, seven days to launch

A 15-minute story talk that introduces AI Gateway through one fictional launch week. Caldova
Pharmaceuticals is launching Aurelis 10 mg tablets, four teams want AI at once, and the platform
team puts AI Gateway in front of all of it: one day per theme, from the first model alias to the
chargeback on day 7. Caldova, Aurelis and every person, batch and report in the story are
fictional, and nothing in the talk is medical advice. Every name, alias, key, model and result on the slides comes from the challenges and walkthroughs of this hack; only the chargeback numbers on day 7 are illustrative.

![Cover slide](cover.png)

## What is in this folder

| File | What it is |
|---|---|
| `caldova-seven-days.html` | The deck as one self-contained file. Use this one to present. |
| `deck/` | The editable source: `index.html` (slides, timing and speaker script in the `deck-data` block), `caldova.css`, the carton theme in `theme/`, and Reveal.js plus the beat engine in `vendor/`. |
| `caldova-seven-days-audience.pdf` | The audience leaflet, two pages. It has no speaker script, so you can share it. |
| `caldova-seven-days-storyboard.pdf` | For the presenter: the idea, the run of show, then one page per slide with the picture, the clicks and the first-person script with `[m:ss]` and `[click]` markers. |

## Present it

1. Open `caldova-seven-days.html` in Edge or Chrome. It works offline and from `file://`.
2. Press `F` for full screen. Right arrow or space plays the next beat; each slide builds in a few clicks.
3. Press `S` for the speaker notes window, or `P` for the presenter console with the timer.
4. Slide 5 is the live demo in the portal at https://ai.gateway.azure.com. If the network fails,
   the same steps are in the leaflet and in the storyboard.

The strip at the foot of every slide is a seven-day blister pack: one cavity is pushed through per
day of the story.

## Change it

Edit `deck/index.html` and `deck/caldova.css`, open `deck/index.html` to check, then rebuild the
single file and the PDFs with the scripts of the keynote-storyteller skill
(`check-story.js`, `check-layout.js`, `export-print.js` and `bundle-deck.js`). Keep the writing free
of em and en dashes.
