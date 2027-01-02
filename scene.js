"use strict";
/* What the scenes in a Nekox window share: films on one clock, which rest while nobody sees them.
   play() is called when the window comes into sight, and when its size has changed. */
function theatre(app, play) {
  const s = { runs: [], long: 0, seen: false, one: q => app.querySelector(q), all: q => [...app.querySelectorAll(q)] };
  /* Frames are [second, style]; the first and the last hold to the ends. */
  s.film = (e, frames, more) => {
    const a = e.animate([[0, frames[0][1]], ...frames, [s.long, frames.at(-1)[1]]].map(([t, f]) => ({ offset: Math.min(1, t / s.long), ...f })), { duration: s.long * 1000, fill: "both", ...more });
    s.runs.push(a); return a;
  };
  s.come = (e, t, from = "translateY(.5em)") => s.film(e, [[t, { opacity: 0, transform: from }], [t + .35, { opacity: 1, transform: "none" }]]);
  s.during = (e, from, to, max = 1) => s.film(e, [[from, { opacity: 0 }], [from + .25, { opacity: max }], [to, { opacity: max }], [to + .25, { opacity: 0 }]]);
  s.flip = (off, on, t) => { s.film(off, [[t, { opacity: 1 }], [t + .3, { opacity: 0 }]]); s.film(on, [[t, { opacity: 0 }], [t + .3, { opacity: 1 }]]); };
  s.stop = () => { s.runs.forEach(a => { a.onfinish = null; a.cancel(); }); s.runs = []; };
  /* The place of the selection over a row of the sidebar. */
  s.row = k => { const p = s.one(`[data-row="${k}"]`); return `translateY(${p.offsetTop + (p.offsetHeight - s.one(".t-sel").offsetHeight) / 2}px)`; };
  let width = 0;
  new IntersectionObserver(o => { const is = o.at(-1).isIntersecting; if (is === s.seen) return; s.seen = is; if (is) play(); else s.stop(); }, { threshold: .15 }).observe(app);
  new ResizeObserver(() => { if (width && width !== app.offsetWidth) play(); width = app.offsetWidth; }).observe(app);
  document.fonts?.ready.then(() => play());
  return s;
}
