/* Presenter console for Reveal.js talks. Dependency-free; works offline from file:// and over http.

   Load after deck-data.js (and story-kit.js if used), before startDeck(), with assets/presenter.css.
   In the audience window press P: a second window opens with ?presenter. It runs the same deck as a
   preview and shows, from deck data: chapter, slide and step, what this step shows, the SAY script for
   this step (zoom with + and -, remembered), what comes next, a "To the room" cue when the step has one,
   and elapsed versus planned time for the talk, the chapter and the slide (green, amber, red).

   Keys in the presenter window drive both decks: arrows, Space, Page Up/Down, B (blackout, mirrored),
   M (sketch layer, mirrored), R (rehearsal recorder), T (start or pause the timer), 0 (reset the timer).
   Plain Reveal speaker notes (S) are untouched for decks that prefer them.

   Sync: BroadcastChannel, a localStorage "storage" event as fallback, and window.postMessage to the
   opener, the opened window and the parent frame (for a deck embedded in an iframe). Every message is
   tagged with the deck slug and de-duplicated, so the three routes never apply a change twice.
   A host page can drive an embedded deck: frame.postMessage({ ns: 'wow-deck', deck: slug, from: 'host',
   id: 'host:1', type: 'state', h: 2, v: 0, f: 0, paused: false }, '*').
*/
(() => {
  const params = new URLSearchParams(location.search);
  if (params.has('print-pdf') || params.has('export')) return;
  // Reveal's speaker view (S) loads the deck in preview iframes with ?receiver; the "upcoming" preview sits
  // one step ahead. Syncing from those previews drives the audience forward in a loop, so they stay silent.
  if (params.has('receiver')) return;
  const role = params.has('presenter') ? 'presenter' : 'audience';
  const NS = 'wow-deck';
  const data = (window.DeckData && DeckData.get()) || { slides: [] };
  const slug = data.slug || location.pathname.split('/').slice(-2).join('/');
  const me = `${role}:${Math.random().toString(36).slice(2, 9)}`;
  const $ = (r, s) => r.querySelector(s);
  let seq = 0, presenterWin = null, applying = false;
  const seen = new Set();

  // ---------------------------------------------------------------- transport
  let channel = null;
  try { channel = new BroadcastChannel(`${NS}:${slug}`); } catch (e) { channel = null; }
  const peers = () => [window.opener, presenterWin, window.parent !== window ? window.parent : null].filter(w => w && !w.closed && w !== window);
  function send(type, body = {}) {
    const msg = Object.assign({ ns: NS, deck: slug, from: me, id: `${me}:${++seq}`, type }, body);
    if (channel) try { channel.postMessage(msg); } catch (e) { /* closed */ }
    try { localStorage.setItem(`${NS}:${slug}`, JSON.stringify(msg)); } catch (e) { /* storage blocked */ }
    peers().forEach(w => { try { w.postMessage(msg, '*'); } catch (e) { /* gone */ } });
  }
  function receive(msg) {
    if (!msg || msg.ns !== NS || msg.deck !== slug || msg.from === me || seen.has(msg.id)) return;
    seen.add(msg.id); if (seen.size > 300) seen.delete(seen.values().next().value);
    handle(msg);
  }
  if (channel) channel.onmessage = e => receive(e.data);
  addEventListener('storage', e => { if (e.key === `${NS}:${slug}` && e.newValue) try { receive(JSON.parse(e.newValue)); } catch (err) { /* ignore */ } });
  addEventListener('message', e => receive(e.data));

  // ---------------------------------------------------------------- deck state
  const state = () => {
    const i = Reveal.getIndices();
    const cur = Reveal.getCurrentSlide();
    return { h: i.h, v: i.v || 0, f: i.f === undefined ? -1 : i.f, paused: Reveal.isPaused(), sketch: !!(window.StoryKit && StoryKit.isDrawn(cur)) };
  };
  function apply(s) {
    applying = true;
    try {
      if (!s.paused && Reveal.isPaused()) Reveal.togglePause(false);
      const c = state();
      if (c.h !== s.h || c.v !== s.v || c.f !== s.f) {
        Reveal.slide(s.h, s.v, s.f);
        const sec = Reveal.getCurrentSlide();
        // A jump of several beats at once (Show all on the other side) settles instead of replaying one beat.
        if (window.TalkDeck && sec.dataset.scene && (c.h !== s.h || Math.abs(c.f - s.f) > 1)) TalkDeck.settle(sec, s.f + 1);
      }
      if (window.StoryKit && s.sketch !== undefined && StoryKit.isDrawn(Reveal.getCurrentSlide()) !== s.sketch) StoryKit.sketch(s.sketch, { silent: true });
      if (!!s.paused !== Reveal.isPaused()) Reveal.togglePause(!!s.paused);
    } finally { applying = false; }
    render();
  }
  const broadcast = () => { if (!applying) send('state', state()); render(); };
  function handle(msg) {
    if (msg.type === 'state') apply(msg);
    else if (msg.type === 'hello') send('state', state());
    else if (msg.type === 'sketch' && window.StoryKit) { StoryKit.sketch(msg.on, { silent: true }); render(); }
  }

  // ---------------------------------------------------------------- audience role
  function openPresenter() {
    const u = new URL(location.href);
    u.searchParams.set('presenter', '');
    presenterWin = window.open(u.href, `wow-presenter-${slug}`.replace(/[^\w-]/g, '_'), 'popup,width=1440,height=900');
    if (!presenterWin) console.warn('The presenter window was blocked: allow pop-ups for this deck, or open it with ?presenter.');
  }

  // ---------------------------------------------------------------- presenter role
  const clock = { running: false, last: 0, talk: 0, per: [], started: false };
  const ZOOM_KEY = 'wow-presenter:say-size';
  let saySize = +(localStorage.getItem(ZOOM_KEY) || 26);
  let ui = null;

  function build() {
    document.documentElement.classList.add('wow-presenter');
    document.title = `Presenter: ${data.title || document.title}`;
    const box = document.createElement('div');
    box.className = 'pc';
    box.setAttribute('role', 'region');
    box.setAttribute('aria-label', 'Presenter console');
    box.innerHTML = `
      <header class="pc-top">
        <p class="pc-where"><span class="pc-chapter"></span><span class="pc-pos"></span></p>
        <div class="pc-timers">
          <p class="pc-t" data-t="talk"><span class="pc-l">Talk</span><b>0:00</b><small></small></p>
          <p class="pc-t" data-t="chapter"><span class="pc-l">Chapter</span><b>0:00</b><small></small></p>
          <p class="pc-t" data-t="slide"><span class="pc-l">Slide</span><b>0:00</b><small></small></p>
        </div>
        <div class="pc-buttons" role="toolbar" aria-label="Presenter controls">
          <button type="button" data-a="timer" aria-label="Start or pause the timer (T)">Start timer</button>
          <button type="button" data-a="reset" aria-label="Reset the timer (0)">Reset</button>
          <button type="button" data-a="black" aria-pressed="false" aria-label="Blackout the audience screen (B)">Blackout</button>
          <button type="button" data-a="smaller" aria-label="Smaller script text (minus)">A&minus;</button>
          <button type="button" data-a="bigger" aria-label="Larger script text (plus)">A+</button>
        </div>
      </header>
      <div class="pc-side">
        <section class="pc-now" aria-label="Now"><h2 class="pc-title"></h2><p class="pc-shows"></p></section>
        <section class="pc-room" aria-label="To the room" hidden><h3>To the room</h3><p></p></section>
        <section class="pc-say" aria-label="Say"><h3>Say</h3><div class="pc-say-text" aria-live="polite"></div></section>
      </div>
      <section class="pc-next" aria-label="Next"><h3>Next</h3><p></p></section>
      <p class="pc-black" role="status" hidden>Blackout: the audience screen is black. Press B to bring it back.</p>`;
    document.body.appendChild(box);
    ui = box;
    box.querySelector('.pc-buttons').addEventListener('click', e => {
      const b = e.target.closest('button'); if (!b) return;
      const a = b.dataset.a;
      if (a === 'timer') toggleTimer();
      if (a === 'reset') resetTimer();
      if (a === 'black') Reveal.togglePause();
      if (a === 'smaller') zoom(-2);
      if (a === 'bigger') zoom(2);
      b.blur();
    });
    box.querySelector('.pc-buttons').addEventListener('keydown', e => { if (e.key === ' ' || e.key === 'Enter') e.stopPropagation(); });
    zoom(0);
    // + and - are not Reveal keys; take them before anything else sees them.
    addEventListener('keydown', e => {
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      if (e.key === '+' || e.key === '=') { zoom(2); e.preventDefault(); e.stopPropagation(); }
      else if (e.key === '-' || e.key === '_') { zoom(-2); e.preventDefault(); e.stopPropagation(); }
    }, true);
    setInterval(tick, 250);
  }

  function zoom(d) {
    saySize = Math.max(16, Math.min(56, saySize + d));
    try { localStorage.setItem(ZOOM_KEY, String(saySize)); } catch (e) { /* ignore */ }
    if (ui) ui.style.setProperty('--say-size', `${saySize}px`);
  }
  function toggleTimer() { clock.running = !clock.running; clock.started = true; clock.last = performance.now(); render(); }
  function resetTimer() { clock.talk = 0; clock.per = []; clock.last = performance.now(); render(); }
  function tick() {
    const now = performance.now();
    if (clock.running) {
      const dt = (now - clock.last) / 1000, i = DeckData.where().index;
      clock.talk += dt;
      if (i >= 0) clock.per[i] = (clock.per[i] || 0) + dt;
    }
    clock.last = now;
    renderTimers();
  }
  const fmt = s => DeckData.mmss(s);
  const tone = (used, planned) => !planned ? 'ok' : used > planned ? 'over' : used > planned * 0.85 ? 'warn' : 'ok';
  function setTimer(name, used, text, cls) {
    const el = $(ui, `[data-t="${name}"]`);
    $(el, 'b').textContent = fmt(used);
    $(el, 'small').textContent = text;
    el.className = `pc-t ${cls}`;
    el.dataset.t = name;
  }
  function renderTimers() {
    if (!ui) return;
    const { index: i, slide } = DeckData.where();
    const starts = DeckData.starts(), total = DeckData.total();
    const slideUsed = clock.per[i] || 0;
    const behind = i >= 0 ? clock.talk - (starts[i] + slideUsed) : 0;
    const drift = Math.abs(behind) < 1 ? 'on time' : behind > 0 ? `${fmt(behind)} behind` : `${fmt(-behind)} ahead`;
    setTimer('talk', clock.talk, `of ${fmt(total)}, ${drift}`, behind > 30 ? 'over' : behind > 10 ? 'warn' : 'ok');
    const ch = DeckData.chapters().find(c => i >= c.from && i <= c.to);
    if (ch) {
      let used = 0; for (let k = ch.from; k <= ch.to; k++) used += clock.per[k] || 0;
      setTimer('chapter', used, `of ${fmt(ch.seconds)}`, tone(used, ch.seconds));
    }
    if (slide) setTimer('slide', slideUsed, `of ${fmt(slide.seconds)}`, tone(slideUsed, +slide.seconds));
    const t = $(ui, '[data-a="timer"]');
    t.textContent = clock.running ? 'Pause timer' : clock.started ? 'Resume timer' : 'Start timer';
    ui.classList.toggle('pc-stopped', !clock.running);
  }

  function render() {
    if (!ui) return;
    const { index: i, slide, step } = DeckData.where();
    const list = DeckData.slides();
    const steps = (slide && slide.steps) || [];
    const cur = steps[step] || {};
    $(ui, '.pc-chapter').textContent = slide ? slide.chapter : '';
    $(ui, '.pc-pos').textContent = slide ? `Slide ${i + 1} of ${list.length}, step ${step + 1} of ${steps.length}` : 'This slide has no deck data';
    $(ui, '.pc-title').textContent = slide ? slide.title : (Reveal.getCurrentSlide().id || '');
    $(ui, '.pc-shows').textContent = cur.shows || '';
    const room = $(ui, '.pc-room');
    room.hidden = !cur.room;
    $(room, 'p').textContent = cur.room || '';
    $(ui, '.pc-say-text').textContent = cur.say || '';
    let next = '';
    if (steps[step + 1]) next = `Click: ${steps[step + 1].shows || 'next step'}`;
    else if (list[i + 1]) next = `Next slide: ${list[i + 1].title}${list[i + 1].chapter !== (slide && slide.chapter) ? ` (new chapter: ${list[i + 1].chapter})` : ''}`;
    else next = 'End of the talk.';
    $(ui, '.pc-next p').textContent = next;
    const black = Reveal.isPaused();
    $(ui, '.pc-black').hidden = !black;
    $(ui, '[data-a="black"]').setAttribute('aria-pressed', String(black));
    ui.classList.toggle('pc-is-black', black);
    renderTimers();
  }

  // ---------------------------------------------------------------- wiring
  function init() {
    if (role === 'presenter') { build(); Reveal.layout(); }
    const local = () => {
      if (!applying && role === 'presenter' && !clock.started) { clock.running = true; clock.started = true; clock.last = performance.now(); }
      broadcast();
    };
    ['slidechanged', 'fragmentshown', 'fragmenthidden'].forEach(ev => Reveal.on(ev, local));
    ['paused', 'resumed'].forEach(ev => Reveal.on(ev, broadcast));
    document.addEventListener('wow:sketch', e => { send('sketch', { on: e.detail.on }); render(); });
    if (role === 'audience') Reveal.addKeyBinding({ keyCode: 80, key: 'P', description: 'Open the presenter console' }, openPresenter);
    else {
      Reveal.addKeyBinding({ keyCode: 80, key: 'P', description: 'Presenter console (already open)' }, () => {});
      Reveal.addKeyBinding({ keyCode: 84, key: 'T', description: 'Start or pause the timer' }, toggleTimer);
      Reveal.addKeyBinding({ keyCode: 48, key: '0', description: 'Reset the timer' }, resetTimer);
    }
    send('hello');
    render();
  }
  window.Presenter = { role, open: openPresenter, send, state, timer: () => ({ running: clock.running, talk: clock.talk, per: clock.per.slice() }) };
  if (window.Reveal && Reveal.on) Reveal.isReady() ? init() : Reveal.on('ready', init);
})();
