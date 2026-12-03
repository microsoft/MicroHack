/* Rehearsal recorder for Reveal.js talks. Dependency-free; no network requests.

   Load after deck-data.js, before startDeck(). Press R to start recording and R again to stop; then
   Save JSON downloads the run. It logs the actual seconds spent on every slide and every step, next to
   the planned seconds from deck data. scripts/export-storyboard.js --rehearsal <file> shows planned versus
   rehearsed in the storyboard. Use it in the presenter window: it records the run that drives the room.

   The badge lives in a shadow root (deck styles cannot reach it), appears only in the window where R was
   pressed, and never prints. The API for tests: window.__rehearsal = { start, stop, toggle, snapshot,
   save, fileName, recording }.
*/
(() => {
  const params = new URLSearchParams(location.search);
  if (params.has('print-pdf') || params.has('export') || window.__rehearsal) return;
  const D = () => window.DeckData;
  let rec = null, open = null, host = null, root = null, timer = 0, last = null;

  const now = () => performance.now();
  const mark = () => {
    if (!rec) return;
    const t = now();
    if (open) { open.ms += t - open.since; rec.log.push({ id: open.id, slide: open.slide, step: open.step, seconds: Math.round(open.ms / 100) / 10 }); }
    const w = D().where();
    open = { id: w.slide ? w.slide.id : (w.sec && w.sec.id) || `slide-${w.index + 1}`, slide: w.index, step: w.step, since: t, ms: 0 };
  };

  function snapshot() {
    const src = rec || last; if (!src) return null;
    const log = src.log.slice();
    if (rec && open) log.push({ id: open.id, slide: open.slide, step: open.step, seconds: Math.round((now() - open.since) / 100) / 10 });
    const data = D().get() || { slides: [] };
    const slides = (data.slides || []).map(s => {
      const mine = log.filter(e => e.id === s.id), steps = (s.steps || []).map(() => 0);
      mine.forEach(e => { steps[e.step] = Math.round(((steps[e.step] || 0) + e.seconds) * 10) / 10; });
      return { id: s.id, title: s.title, chapter: s.chapter, planned: +s.seconds || 0, rehearsed: Math.round(mine.reduce((a, e) => a + e.seconds, 0) * 10) / 10, steps };
    });
    return {
      deck: data.slug || document.title, title: data.title || document.title, recorded_at: src.at,
      planned_seconds: D().total(), rehearsed_seconds: Math.round(log.reduce((a, e) => a + e.seconds, 0) * 10) / 10,
      slides, log,
    };
  }
  const fileName = () => { const s = snapshot(); const stamp = (s ? s.recorded_at : new Date().toISOString()).slice(0, 16).replace(/[:T]/g, '-'); return `rehearsal-${(s && s.deck || 'deck').replace(/[^\w-]+/g, '-')}-${stamp}.json`; };
  function save() {
    const s = snapshot(); if (!s) return null;
    const a = document.createElement('a');
    a.href = URL.createObjectURL(new Blob([JSON.stringify(s, null, 2)], { type: 'application/json' }));
    a.download = fileName(); document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
    return s;
  }

  // ---------------------------------------------------------------- badge in a shadow root
  function badge() {
    if (host) return;
    host = document.createElement('div');
    host.id = 'wow-rehearsal';
    root = host.attachShadow({ mode: 'open' });
    root.innerHTML = `<style>
      :host { all: initial; position: fixed; left: 16px; bottom: 16px; z-index: 2147483000; font: 600 13px "Segoe UI", system-ui, sans-serif; }
      @media print { :host { display: none !important; } }
      .b { display: flex; align-items: center; gap: 10px; padding: 8px 12px; border-radius: 10px; background: rgba(12, 14, 18, 0.92); color: #EDF2F7; box-shadow: 0 0 0 1px rgba(255,255,255,.14); }
      .dot { width: 10px; height: 10px; border-radius: 50%; background: #FF5A5F; }
      .idle .dot { background: #9AA4B2; }
      button { font: inherit; padding: 4px 10px; border-radius: 7px; border: 1px solid rgba(255,255,255,.2); background: #1B212B; color: inherit; cursor: pointer; }
      button:focus-visible, button:hover { outline: 2px solid #FFB547; outline-offset: 2px; }
      @media (prefers-reduced-motion: no-preference) { .rec .dot { animation: blink 1.2s steps(2, start) infinite; } @keyframes blink { to { visibility: hidden; } } }
    </style><div class="b" role="status" aria-live="polite"><span class="dot" aria-hidden="true"></span><span class="t"></span>
      <button type="button" data-a="toggle"></button><button type="button" data-a="save">Save JSON</button><button type="button" data-a="close" aria-label="Hide the recorder">Hide</button></div>`;
    root.addEventListener('click', e => {
      const b = e.target.closest('button'); if (!b) return;
      if (b.dataset.a === 'toggle') toggle();
      if (b.dataset.a === 'save') save();
      if (b.dataset.a === 'close') { if (rec) stop(); host.remove(); host = null; }
    });
    root.addEventListener('keydown', e => e.stopPropagation());
    document.body.appendChild(host);
  }
  function paint() {
    if (!root) return;
    const s = snapshot(), w = D().where();
    root.querySelector('.b').className = `b ${rec ? 'rec' : 'idle'}`;
    root.querySelector('.t').textContent = rec
      ? `REC ${D().mmss(s ? s.rehearsed_seconds : 0)} of ${D().mmss(D().total())}, slide ${w.index + 1} step ${w.step + 1}`
      : `Recorded ${D().mmss(s ? s.rehearsed_seconds : 0)} of ${D().mmss(D().total())}`;
    root.querySelector('[data-a="toggle"]').textContent = rec ? 'Stop (R)' : 'Record again (R)';
    root.querySelector('[data-a="save"]').disabled = !s;
  }

  function start() { badge(); rec = { at: new Date().toISOString(), log: [] }; open = null; mark(); clearInterval(timer); timer = setInterval(paint, 500); paint(); }
  function stop() { if (!rec) return; mark(); open = null; last = rec; rec = null; clearInterval(timer); paint(); }
  function toggle() { rec ? stop() : start(); }

  function init() {
    ['slidechanged', 'fragmentshown', 'fragmenthidden'].forEach(ev => Reveal.on(ev, () => { mark(); paint(); }));
    Reveal.addKeyBinding({ keyCode: 82, key: 'R', description: 'Start or stop the rehearsal recorder' }, toggle);
  }
  window.__rehearsal = { start, stop, toggle, snapshot, save, fileName, get recording() { return !!rec; } };
  if (window.Reveal && Reveal.on) Reveal.isReady() ? init() : Reveal.on('ready', init);
})();
