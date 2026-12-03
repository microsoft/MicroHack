/* Deck data: the single source of truth for the talk (slides, chapters, planned seconds, steps, script).
   The presenter console, the rehearsal recorder, the story clock, scripts/check-deck-data.js and
   scripts/export-storyboard.js all read it through window.DeckData.

   Where the data lives (both work offline, also from file://):
   - inline:  <script type="application/json" id="deck-data"> ...the JSON... </script>   (preferred)
   - script:  <script src="deck-data.js-like file"> window.DECK_DATA = { ... } </script>
   fetch() of a .json file does not work from file://, so do not load it that way.

   Load after reveal.js and before startDeck(). Each <section> carries id="<slide id>" so slides and data
   are matched by id; a slide has one step per beat (beat 0 on arrival, then one per click).
   On ready it reports mismatches with console.error, so scripts/walk-deck.js fails on them too.
*/
(() => {
  let cache = null;
  const read = () => {
    if (cache) return cache;
    const tag = document.getElementById('deck-data');
    try { cache = tag ? JSON.parse(tag.textContent) : (window.DECK_DATA || null); }
    catch (e) { console.error('deck-data is not valid JSON:', e.message); cache = null; }
    return cache;
  };
  const slides = () => (read() || { slides: [] }).slides || [];
  // An optional slide (an alternate path such as a scripted demo behind the down arrow) has no planned time.
  const secs = s => (s.optional ? 0 : +s.seconds || 0);

  // Planned start (seconds) of every slide, in order.
  const starts = () => { let t = 0; return slides().map(s => { const at = t; t += secs(s); return at; }); };
  const total = () => { const d = read(); return d && d.total_seconds ? +d.total_seconds : slides().reduce((a, s) => a + secs(s), 0); };
  const chapters = () => {
    const out = [], st = starts();
    slides().forEach((s, i) => {
      const last = out[out.length - 1];
      if (last && last.title === s.chapter) { last.to = i; last.seconds += secs(s); }
      else out.push({ title: s.chapter, from: i, to: i, start: st[i], seconds: secs(s) });
    });
    return out;
  };
  const mmss = sec => { sec = Math.max(0, Math.round(sec)); return `${Math.floor(sec / 60)}:${String(sec % 60).padStart(2, '0')}`; };

  // Live helpers (need Reveal).
  const sections = () => (window.Reveal && Reveal.getSlides ? Reveal.getSlides() : [...document.querySelectorAll('.reveal .slides section:not(.stack)')]);
  const indexOf = sec => {
    const list = slides(); if (!sec) return -1;
    const byId = sec.id ? list.findIndex(s => s.id === sec.id) : -1;
    return byId >= 0 ? byId : sections().indexOf(sec);
  };
  const beatsOf = sec => sec.dataset.scene ? sec.querySelectorAll(':scope > .fragment.beat').length + 1 : sec.querySelectorAll('.fragment').length + 1;
  // The step a slide is on: the number of fragments shown (beat markers or ordinary fragments).
  const stepOf = sec => (sec.dataset.scene ? sec.querySelectorAll(':scope > .fragment.beat.visible') : sec.querySelectorAll('.fragment.visible')).length;
  const where = () => {
    const sec = window.Reveal && Reveal.getCurrentSlide && Reveal.getCurrentSlide();
    const i = indexOf(sec), s = slides()[i];
    return { sec, index: i, slide: s || null, step: sec ? stepOf(sec) : 0 };
  };

  // Mismatches between the deck and its data, as readable strings.
  const problems = () => {
    const d = read(), out = [];
    if (!d) return ['no deck data: add <script type="application/json" id="deck-data">'];
    const deck = sections(), list = slides();
    if (deck.length !== list.length) out.push(`deck has ${deck.length} slides, deck data has ${list.length}`);
    deck.forEach((sec, i) => {
      const s = list[i]; if (!s) return;
      if (sec.id !== s.id) out.push(`slide ${i + 1}: section id "${sec.id}" does not match deck data id "${s.id}"`);
      const n = beatsOf(sec), m = (s.steps || []).length;
      if (n !== m) out.push(`slide ${i + 1} "${s.id}": ${m} step${m === 1 ? '' : 's'} in deck data, ${n} beat${n === 1 ? '' : 's'} in the deck`);
    });
    const sum = list.reduce((a, s) => a + secs(s), 0);
    if (d.total_seconds && sum !== +d.total_seconds) out.push(`planned seconds add up to ${sum}, talk length is ${d.total_seconds}`);
    return out;
  };

  // The speaker script of one slide, with [m:ss, length] at the start and [click] before every later step.
  const scriptOf = i => {
    const s = slides()[i]; if (!s) return '';
    const head = `[${mmss(starts()[i])}, ${s.seconds} s]`;
    return [head, ...(s.steps || []).map((st, k) => `${k ? '[click] ' : ''}${st.say || ''}`.trim())].join(' ').trim();
  };
  // Decks without their own <aside class="notes"> get them from deck data, so S shows the same script.
  const fillNotes = () => {
    const list = slides(), deck = [...document.querySelectorAll('.reveal .slides section:not(.stack)')];
    deck.forEach(sec => {
      const i = list.findIndex(s => s.id === sec.id);
      if (i < 0 || sec.querySelector(':scope > aside.notes')) return;
      const a = document.createElement('aside');
      a.className = 'notes';
      a.textContent = scriptOf(i);
      sec.appendChild(a);
    });
  };

  window.DeckData = { get: read, slides, secs, starts, total, chapters, mmss, indexOf, beatsOf, stepOf, where, problems, scriptOf };
  fillNotes();

  if (window.Reveal && Reveal.on) {
    const check = () => problems().forEach(p => console.error(`deck data: ${p}`));
    Reveal.isReady() ? check() : Reveal.on('ready', check);
  }
})();
