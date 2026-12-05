/* Theme runtime for keynote-storyteller decks: auto scenes from markup, the theme's signature motif, its
   signature transition and speaker notes built from deck data. Runs on wow-reveal-presentations' beat engine
   (../../../wow-reveal-presentations/assets).

   Load order: reveal.js, plugin/notes.js, your own SCENES (optional), this file, art.js (optional),
   beat-engine.js, deck-data.js, presenter.js, rehearsal.js, then Themes.start() instead of startDeck().
   Load wow's motion.css, then one theme stylesheet (carton.css, transit.css or poster.css), then the talk's
   own stylesheet. Set <html data-theme="..."> (or ?theme= to preview the starter).

   Auto scenes
   - A <section id="x" data-layout="statement"> without its own SCENES entry gets one from its markup: every
     element with a k-* class arrives in document order, 260 ms apart, on the beat in data-b (default 0).
     data-at="ms" sets the delay within the beat. data-count="n" counts the element up to n.
     Elements inside [data-own] are left to your own SCENES entry.
   - Beat markers (<span class="fragment beat">) are added to match, so deck data needs one step per beat.

   Signature motif (one per theme, on every slide, built from data-stop on the sections):
   - carton:  a blister strip at the foot of the slide, one cavity per distinct data-stop. Past stops are
              pushed through, the current one holds a tablet, later ones are sealed. data-strip="sealed" or
              "done" on a section forces every cavity sealed or empty (cover, close).
              <html data-strip-label="LOT ..."> prints a lot line beside the strip.
   - transit: a line across the top with a station per data-stop; the current station is named.
   - poster:  an outlined slide index and a colour band; data-field="ink|red|blue|cream" sets the field.
   Slides with data-bare get no chrome (use it sparingly: the motif belongs on every slide).

   Signature transition on slide change (off for print, ?static and reduced motion):
   - carton:  the carton flap swings open and the last cavity is pushed through.
   - transit: the train runs to the next station.
   - poster:  a colour field slams across and opens.

   Speaker notes: when a section has no <aside class="notes">, one is written from deck data, first step
   "[m:ss] say", every further step "[click] [m:ss] say", so the Reveal notes window (S) and the storyboard
   carry the same timed script.
*/
(() => {
  const params = new URLSearchParams(location.search);
  const html = document.documentElement;
  const theme = params.get('theme') || html.dataset.theme || 'carton';
  html.dataset.theme = theme;
  const printing = params.has('print-pdf') || params.has('export');
  const still = () => printing || params.has('static') || matchMedia('(prefers-reduced-motion: reduce)').matches;
  const K = ':is([class^="k-"], [class*=" k-"])';
  const $$ = (r, s) => [...r.querySelectorAll(s)];
  const sections = () => $$(document, '.reveal .slides section').filter(s => !s.querySelector(':scope > section'));
  const esc = s => String(s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

  function autoScenes() {
    window.SCENES = window.SCENES || {};
    sections().forEach(sec => {
      if (!sec.dataset.scene) sec.dataset.scene = sec.id;
      sec.classList.add('scene');
      const name = sec.dataset.scene;
      if (SCENES[name]) return;
      const els = $$(sec, K).filter(e => !e.closest('[data-own]'));
      const last = Math.max(0, ...els.map(e => +e.dataset.b || 0));
      const beats = Array.from({ length: last + 1 }, () => []);
      const n = Array(last + 1).fill(0);
      els.forEach(e => {
        const b = +e.dataset.b || 0;
        const at = e.dataset.at !== undefined ? +e.dataset.at : n[b]++ * 260;
        beats[b].push([at, live => { Beat.show(e, live); if (e.dataset.count) Beat.count(e, +e.dataset.count, live, 1300, +(e.dataset.dec || 0)); }]);
      });
      beats.forEach(b => b.sort((x, y) => x[0] - y[0]));
      SCENES[name] = { beats: beats.map(b => (b.length ? b : [[0, () => {}]])) };
      const have = sec.querySelectorAll(':scope > .fragment.beat').length;
      for (let i = have; i < last; i++) sec.insertAdjacentHTML('beforeend', '<span class="fragment beat"></span>');
    });
  }

  // ------------------------------------------------------------------ speaker notes from deck data
  const mmss = s => { s = Math.max(0, Math.round(s)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`; };
  const wordCount = t => (String(t || '').match(/[\p{L}\p{N}]+/gu) || []).length;
  function timedScript(data) {
    let at = 0;
    return (data.slides || []).map(s => {
      const steps = s.steps || [], secs = s.optional ? 0 : +s.seconds || 0;
      const total = steps.reduce((a, st) => a + Math.max(1, wordCount(st.say)), 0) || 1;
      let t = at;
      const lines = steps.map((st, k) => {
        const line = `${k ? '[click] ' : ''}[${mmss(t)}] ${st.say || ''}`;
        t += (secs * Math.max(1, wordCount(st.say))) / total;
        return line;
      });
      at += secs;
      return { id: s.id, lines };
    });
  }
  function notes() {
    const tag = document.getElementById('deck-data');
    let data = null;
    try { data = tag ? JSON.parse(tag.textContent) : window.DECK_DATA; } catch (e) { return; }
    if (!data) return;
    const byId = Object.fromEntries(timedScript(data).map(x => [x.id, x.lines]));
    sections().forEach(sec => {
      if (sec.querySelector('aside.notes') || !byId[sec.id]) return;
      sec.insertAdjacentHTML('beforeend', `<aside class="notes">${byId[sec.id].map(l => `<p>${esc(l)}</p>`).join('')}</aside>`);
    });
  }

  // ------------------------------------------------------------------ signature motifs
  const stops = () => sections().filter(s => s.dataset.stop);
  const stopLabels = () => [...new Set(stops().map(s => s.dataset.stop))];
  const currentStop = sec => {
    if (sec.dataset.stop) return { label: sec.dataset.stop, here: true };
    const all = sections();
    for (let k = all.indexOf(sec) - 1; k >= 0; k--) if (all[k].dataset.stop) return { label: all[k].dataset.stop, here: false };
    return { label: null, here: false };
  };
  const motif = {
    carton(sec) {
      const labels = stopLabels();
      const cur = currentStop(sec), ci = cur.label ? labels.indexOf(cur.label) : -1;
      const mode = sec.dataset.strip || '';
      const cw = labels.length <= 7 ? 60 : 50, gap = labels.length <= 7 ? 14 : 12, pad = 18, w = pad * 2 + labels.length * cw + (labels.length - 1) * gap;
      const cells = labels.map((label, k) => {
        const x = pad + k * (cw + gap);
        let state = k < ci ? 'popped' : k === ci ? (cur.here ? 'here' : 'popped') : 'sealed';
        if (mode === 'sealed') state = 'sealed';
        if (mode === 'done') state = 'popped';
        const short = label.length > 6 ? label.slice(0, 6) : label;
        const teeth = Math.round((cw - 8) / 6), tw = (cw - 8) / teeth;
        const zig = dir => Array.from({ length: teeth }, (_, t) => `l${(dir * tw).toFixed(2)} ${t % 2 ? -4 : 4}`).join(' ');
        const torn = `M${x + 4} 14 ${zig(1)} V34 ${zig(-1)} Z`;
        return `<g class="ca-cell ${state}" data-k="${k}">
          <rect x="${x}" y="10" width="${cw}" height="28" rx="14" class="ca-dome"/>
          <path d="${torn}" class="ca-tear"/>
          <rect x="${x + 9}" y="17" width="${cw - 18}" height="14" rx="7" class="ca-pill"/>
          <text x="${x + cw / 2}" y="54" class="ca-day">${esc(short)}</text></g>`;
      }).join('');
      const lot = html.dataset.stripLabel || '';
      sec.insertAdjacentHTML('beforeend', `<div class="ca-strip" aria-hidden="true" style="width:${w}px">`
        + `<svg viewBox="0 0 ${w} 62" width="${w}" height="62"><rect x="1" y="1" width="${w - 2}" height="60" rx="10" class="ca-foil"/>`
        + `<path d="M1 46 H${w - 1}" class="ca-perf"/>${cells}</svg></div>`
        + (lot ? `<p class="ca-lot" aria-hidden="true">${esc(lot)}</p>` : ''));
    },
    transit(sec) {
      const list = stops(), x0 = 96, w = 1088;
      const here = list.indexOf(sec);
      const xs = list.map((s, k) => x0 + (list.length > 1 ? (k * w) / (list.length - 1) : w / 2));
      const st = xs.map((x, k) => `<span class="tr-stop ${k < here ? 'past' : k === here ? 'here' : ''}" style="left:${x}px"></span>`).join('');
      const label = here >= 0 ? `<span class="tr-name" style="left:${Math.min(Math.max(xs[here], 170), 1110)}px">${esc(sec.dataset.stop)}</span>` : '';
      sec.insertAdjacentHTML('beforeend', `<div class="tr-line" aria-hidden="true"><span class="tr-rail"></span><span class="tr-done" style="width:${here >= 0 ? xs[here] - x0 : 0}px"></span>${st}${label}<span class="tr-train" style="left:${here >= 0 ? xs[here] : x0}px"></span></div>`);
    },
    poster(sec, i) {
      sec.insertAdjacentHTML('beforeend', `<span class="po-band" aria-hidden="true"></span><p class="po-index" aria-hidden="true" data-overlap-ok>${String(i + 1).padStart(2, '0')}</p>`);
    },
  };

  // ------------------------------------------------------------------ signature transitions
  let lastX = null;
  const overlay = (cur, cls, ms) => { const t = document.createElement('div'); t.className = cls; t.setAttribute('aria-hidden', 'true'); cur.appendChild(t); setTimeout(() => t.remove(), ms); };
  const transition = {
    carton(prev, cur) {
      overlay(cur, 'ca-flap', 900);
      const a = currentStop(prev), b = currentStop(cur), labels = stopLabels();
      const ia = labels.indexOf(a.label), ib = labels.indexOf(b.label);
      if (ib > ia && ia >= 0) { const cell = cur.querySelector(`.ca-cell[data-k="${ia}"]`); if (cell) { cell.classList.remove('push'); void cell.getBoundingClientRect(); cell.classList.add('push'); } }
      const here = cur.querySelector('.ca-cell.here');
      if (here && ib !== ia) { here.classList.remove('land'); void here.getBoundingClientRect(); here.classList.add('land'); }
    },
    transit(prev, cur) {
      const tr = cur.querySelector('.tr-train'); if (!tr) return;
      const to = tr.style.left;
      if (lastX !== null && lastX !== to) { tr.style.transition = 'none'; tr.style.left = lastX; void tr.offsetWidth; tr.style.transition = ''; tr.style.left = to; }
      lastX = to;
    },
    poster(prev, cur) { overlay(cur, 'po-slam', 1000); },
  };

  function start(options = {}) {
    autoScenes();
    notes();
    sections().forEach((sec, i, all) => { if (!sec.hasAttribute('data-bare') && motif[theme]) motif[theme](sec, i, all); });
    Reveal.on('ready', ({ currentSlide }) => { const tr = currentSlide && currentSlide.querySelector('.tr-train'); if (tr) lastX = tr.style.left; });
    Reveal.on('slidechanged', ({ previousSlide, currentSlide }) => {
      if (!still() && previousSlide && transition[theme]) transition[theme](previousSlide, currentSlide);
      else { const tr = currentSlide.querySelector('.tr-train'); if (tr) lastX = tr.style.left; }
    });
    window.startDeck(Object.assign({ transition: 'none', backgroundTransition: 'none' }, options));
  }

  window.Themes = { theme, start, autoScenes, notes, timedScript, motif, transition };
})();
