"use strict";
/* Agents at work together. Both pictures run while they are seen, and stand still for whoever wants no motion. */
const TALK = 25, HIVE = 31, RIDE = 2.6, PACE = 1.5; // seconds; the talk runs that much slower than its times say

function stage(box, length, pace = 1) {
  const em = parseFloat(getComputedStyle(box).fontSize), ties = box.querySelector(".ties"), relay = box.querySelector(".relay"), runs = [];
  const svg = (name, set) => { const e = ties.appendChild(document.createElementNS("http://www.w3.org/2000/svg", name)); for (const k in set) e.setAttribute(k, set[k]); return e; };
  /* Frames are [second, style]; what the first and the last say holds to the ends. */
  const film = (e, frames, more) => {
    const all = [[0, frames[0][1]], ...frames, [length, frames.at(-1)[1]]];
    runs.push(e.animate(all.map(([s, f]) => ({ offset: s / length, ...f })), { duration: length * 1000 * pace, iterations: Infinity, ...more }));
  };
  ties.replaceChildren();
  return {
    em, relay, runs, svg, film, end: length - .7,
    at: e => ({ x: e.offsetLeft, y: e.offsetTop, w: e.offsetWidth, h: e.offsetHeight, cx: e.offsetLeft + e.offsetWidth / 2, cy: e.offsetTop + e.offsetHeight / 2 }),
    line: (d, name = "") => svg("path", { d, class: name }),
    seen: (e, ...spans) => film(e, spans.flatMap(([from, to]) => [[from, { opacity: 0 }], [from + .25, { opacity: 1 }], [to, { opacity: 1 }], [to + .25, { opacity: 0 }]])),
    /* axon lights up for everything that passes. */
    light: times => film(relay, times.sort((x, y) => x - y).flatMap(t => [[t - .01, { boxShadow: "0 0 0 0 #2fe99a00" }], [t, { boxShadow: "0 0 0 0 #2fe99ab3" }], [t + .55, { boxShadow: `0 0 0 ${1.1 * em}px #2fe99a00` }]]), { pseudoElement: "::before" }),
  };
}

/* Everything is laid out along the way (across the screen, or down it on a phone) and beside it. */
function plan({ em, relay, line, at }, first) {
  const a = at(first), r = at(relay), below = r.y >= a.y + a.h, spot = (way, side) => below ? `${side} ${way}` : `${way} ${side}`;
  const span = q => below ? [q.y, q.y + q.h, q.cx] : [q.x, q.x + q.w, q.cy], [, from, mid] = span(a), [near, far] = span(r), apart = below ? 5 * em : 3.7 * em, gap = .35 * em;
  const arrow = (start, stop, side) => {
    const way = Math.sign(stop - start), s = start + way * gap, e = stop - way * gap, t = .42 * em;
    line(`M${spot(s, side)}L${spot(e, side)}`, "runs"); line(`M${spot(e - way * t, side - t)}L${spot(e, side)}L${spot(e - way * t, side + t)}`, "tip");
  };
  return { r, below, span, spot, from, near, far, heart: (near + far) / 2, gap, OUT: mid - apart, BACK: mid + apart, arrow };
}

/* A window: a line comes when its time has come, and the older ones move up. */
function terminal({ em, film, end }, log) {
  const roll = log.firstElementChild, moves = []; let up = 0;
  for (const p of roll.children) {
    const t = +p.dataset.t, over = p.offsetTop + p.offsetHeight + .2 * em - log.clientHeight;
    const now = over > up ? Math.min(...[...roll.children].map(x => x.offsetTop - .1 * em).filter(y => y >= over)) : up; // never half a line at the top
    if (now > up) moves.push([t, { transform: `translateY(${-up}px)` }], [t + .25, { transform: `translateY(${-now}px)` }]);
    up = now;
    if (!calm) film(p, [[t, { opacity: 0 }], [t + .25, { opacity: 1 }]]);
  }
  roll.style.transform = calm ? `translateY(${-up}px)` : "";
  if (calm) return;
  if (moves.length) film(roll, moves);
  film(log, [[end, { opacity: 1 }], [end + .5, { opacity: 0 }]]);
}

function talk(box) {
  const s = stage(box, TALK, PACE), { em, runs, film, seen, light, at, end } = s, desk = n => box.querySelector("." + n);
  const { below, span, from, near, far, heart, OUT, BACK, arrow } = plan(s, desk("a"));
  const ends = Object.fromEntries(["b", "c"].map(n => { const [to, , c] = span(at(desk(n))), d = (below ? 2.1 : 1.75) * em; return [n, { to, out: c - d, back: c + d }]; }));
  arrow(from, near, OUT); arrow(near, from, BACK);
  for (const { to, out, back } of Object.values(ends)) { arrow(far, to, out); arrow(to, far, back); }
  box.querySelectorAll(".tag").forEach(e => {
    const out = e.dataset.tag === "out", side = out ? OUT : BACK;
    e.style.cssText = below ? `opacity: 1; left: ${side + .8 * em}px; top: ${out ? from + .3 * em : near - 1.7 * em}px` : `opacity: 1; left: ${from + .5 * em}px; top: ${side + (out ? -2.75 : 1.4) * em}px`;
  });
  box.querySelectorAll(".desk").forEach(d => {
    terminal(s, d.querySelector(".log"));
    if (calm) return;
    const busy = d.dataset.busy.split(" ").map(s => s.split("-").map(Number)).map(([x, y]) => [x, Math.min(y, end)]);
    const free = busy.filter(([, y]) => y < end).map(([, y], i) => [y + .3, busy[i + 1] ? busy[i + 1][0] - .3 : end]), check = d.querySelector(".st svg");
    seen(d.querySelector(".spin"), ...busy); if (free.length) seen(check, ...free); else film(check, [[0, { opacity: 0 }]]);
  });
  if (calm) return runs;
  const slips = [...box.querySelectorAll(".slip")];
  slips.forEach(e => {
    const { at: t, to, from: by } = e.dataset, q = ends[to || by], way = to ? [from, OUT, q.to, q.out] : [q.to, q.back, from, BACK];
    const put = (part, w, side, size, opacity = 1) => { const [x, y] = below ? [side, w] : [w, side]; return [+t + part * RIDE, { transform: `translate(${x}px, ${y}px) translate(-50%, -50%) scale(${size})`, opacity }]; };
    const [w0, s0, w1, s1] = way, on = (x, y, k) => x + (y - x) * k;
    film(e, [put(0, w0, s0, 1, 0), put(.05, on(w0, heart, .12), s0, 1), put(.26, on(w0, heart, .62), s0, 1), put(.42, heart, s0, .6), put(.56, heart, s1, .6), put(.74, on(heart, w1, .38), s1, 1), put(.95, on(heart, w1, .88), s1, 1), put(1, w1, s1, 1, 0)]);
  });
  light(slips.map(e => +e.dataset.at + .4 * RIDE));
  return runs;
}

function hive(box) {
  const s = stage(box, HIVE), { em, runs, film, seen, light, line, at, end } = s, boss = box.querySelector(".boss"), mates = [...box.querySelectorAll(".mate")];
  const { r, below, spot, from, near, far, heart, gap, OUT, BACK, arrow } = plan(s, boss), passes = [];
  arrow(from, near, OUT); arrow(near, from, BACK); terminal(s, boss.querySelector(".log"));
  /* Something rides along a path; under axon it is small enough not to stick out. */
  const ride = (e, start, time, path) => {
    const way = line(path, "way"), length = way.getTotalLength(), STEPS = 40;
    film(e, Array.from({ length: STEPS + 1 }, (_, k) => {
      const c = way.getPointAtLength(k / STEPS * length), deep = Math.max(0, 1 - Math.abs((below ? c.y : c.x) - heart) / (far - near) * 1.4);
      return [start + k / STEPS * time, { transform: `translate(${c.x}px, ${c.y}px) translate(-50%, -50%) scale(${1 - .45 * Math.min(1, deep * 2)})`, opacity: k === 0 || k === STEPS ? 0 : 1 }];
    }));
  };
  mates.forEach((m, i) => {
    const q = at(m), edge = below && q.cx < r.cx ? q.x + q.w : q.x, down = `V${q.cy - em}Q${r.cx} ${q.cy} ${edge} ${q.cy}`;
    const tie = line(below ? `M${r.cx} ${far}${down}` : `M${far + gap} ${q.cy}H${q.x - gap}`);
    if (calm) return;
    const asked = +m.dataset.new, open = asked + 1.1, born = asked + 2, sent = +m.dataset.send, given = sent + RIDE, ready = +m.dataset.ready, slot = box.querySelector(`.slot.m${i}`);
    const [make, task, back] = ["make", "task", "back"].map(n => box.querySelectorAll(".slip." + n)[i]);
    /* A new window: asked for, an empty place, an agent in it. */
    ride(make, asked + .1, 1.2, `M${spot(from, OUT)}L${spot(heart, OUT)}`);
    seen(tie, [open, end]); seen(slot, [open, born + .15]);
    film(m, [[born, { opacity: 0, transform: "scale(.7)", easing: "cubic-bezier(.2, 1.4, .4, 1)" }], [born + .55, { opacity: 1, transform: "none" }], [end, { opacity: 1, transform: "none" }], [end + .4, { opacity: 0, transform: "none" }]]);
    film(m, [[born, { outlineColor: "#2fe99a" }], [given, { outlineColor: "#2fe99a" }], [given + .4, { outlineColor: "#2fe99a00" }]]);
    seen(m.querySelector(".fresh"), [born + .2, given]); seen(m.querySelector(".idle"), [born + .2, given - .2]);
    /* Its task, and its report. */
    ride(task, sent + .1, RIDE, below ? `M${OUT} ${from}V${heart}H${r.cx}${down}` : `M${from} ${OUT}H${heart}V${q.cy}H${q.x}`);
    seen(m.querySelector(".duty"), [given + .1, end]); seen(m.querySelector(".spin"), [given + .3, ready]); seen(m.querySelector(".st svg"), [ready + .3, end]);
    ride(back, ready, RIDE, below ? `M${edge} ${q.cy}Q${r.cx} ${q.cy} ${r.cx} ${q.cy - em}V${heart}H${BACK}V${from}` : `M${q.x} ${q.cy}H${heart}V${BACK}H${from}`);
    passes.push(asked + 1, sent + 1.1, ready + 1.1);
  });
  if (calm) return runs;
  const now = n => box.querySelector(`[data-now="${n}"]`), when = k => mates.map(m => +m.dataset[k]), first = k => Math.min(...when(k)), last = k => Math.max(...when(k));
  film(boss.querySelector(".ask"), [[.4, { opacity: 0, transform: "translateY(.6em)" }], [.8, { opacity: 1, transform: "none" }], [end, { opacity: 1, transform: "none" }], [end + .4, { opacity: 0, transform: "none" }]]);
  seen(now("plan"), [1.2, first("new") - .4]); seen(now("make"), [first("new"), last("new") + 2.3]); seen(now("send"), [first("send"), last("send") + 1.6]); seen(now("wait"), [last("send") + 2, last("ready") + RIDE - .3]); seen(now("done"), [last("ready") + RIDE + .1, end]);
  light(passes);
  return runs;
}

const running = new Map();
function rest(e) { (running.get(e) || []).forEach(a => a.cancel()); running.delete(e); e.classList.remove("go"); }
function run(e) {
  rest(e); if (!e.offsetWidth) return;
  running.set(e, (e.matches(".hive") ? hive : talk)(e)); e.classList.toggle("go", !calm);
}
const shows = [...document.querySelectorAll(".talk, .hive")];
const watch = new IntersectionObserver(all => all.forEach(o => { if (o.isIntersecting && !o.target.closest(".alt:not(.on)")) run(o.target); else rest(o.target); }), { threshold: .12 });
const fit = new ResizeObserver(all => all.forEach(o => { if (running.has(o.target)) run(o.target); }));
shows.forEach(e => { watch.observe(e); fit.observe(e); });
document.fonts?.ready.then(() => [...running.keys()].forEach(run));
