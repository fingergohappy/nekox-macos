"use strict";
/* Five scenes in one Nekox window. Each plays once and hands over to the next; without motion they stand still. */
{
  const app = $("app"), list = [...$("t-list").children], s = theatre(app, () => play(now)), { one, all, film, come, during, flip, row } = s;
  let now = "pic";

  const type = (e, from, to) => { const w = e.scrollWidth; film(e, [[from, { width: "0px", easing: `steps(${e.textContent.length})` }], [to, { width: `${w}px` }]]); };
  const at = e => { const a = app.getBoundingClientRect(), r = e.getBoundingClientRect(); return { x: r.left - a.left, y: r.top - a.top, w: r.width, h: r.height, cx: r.left - a.left + r.width / 2, cy: r.top - a.top + r.height / 2 }; };
  const em = () => parseFloat(getComputedStyle(app).fontSize);
  const keys = (t, ...names) => {
    const e = document.createElement("span"); names.forEach(n => e.append(Object.assign(document.createElement("kbd"), { textContent: n }))); one(".t-keys").append(e);
    film(e, [[t, { opacity: 0, transform: "translate(-50%, 1em)" }], [t + .18, { opacity: 1, transform: "translate(-50%, 0)" }], [t + .38, { opacity: 1, transform: "translate(-50%, .5em)" }], [t + .55, { opacity: 1, transform: "translate(-50%, 0)" }], [t + 1.1, { opacity: 1, transform: "translate(-50%, 0)" }], [t + 1.35, { opacity: 0, transform: "translate(-50%, 0)" }]]);
  };
  /* The pointer: [second, x, y], and when it presses. */
  const point = (way, tap) => {
    const spot = ([, x, y]) => `translate(${x}px, ${y}px)`, ease = "cubic-bezier(.4, 0, .2, 1)", last = way.at(-1);
    film(one(".t-cur"), [[way[0][0], { opacity: 0, transform: spot(way[0]), easing: ease }], ...way.slice(1).map(p => [p[0], { opacity: 1, transform: spot(p), easing: ease }]), [last[0] + 1, { opacity: 1, transform: spot(last) }], [last[0] + 1.3, { opacity: 0, transform: spot(last) }]]);
    if (tap) film(one(".t-tap"), [[tap, { opacity: 1, transform: `${spot(last)} scale(.3)` }], [tap + .45, { opacity: 0, transform: `${spot(last)} scale(1)` }]].flatMap((f, i) => i ? [f] : [[tap - .01, { opacity: 0, transform: `${spot(last)} scale(.3)` }], f]));
  };
  const rows = { pic: "login", paste: "export", doc: "plan", note: "plan", find: "plan" };

  const scenes = {
    pic: [11, () => {
      const shot = one(".t-shot"), card = at(shot), W = app.offsetWidth, H = app.offsetHeight, size = Math.min(W * .84 / card.w, H * .86 / card.h);
      const big = `translate(${W / 2 - card.cx}px, ${H / 2 - card.cy}px) scale(${size})`, ease = "cubic-bezier(.2, .9, .3, 1)";
      film(shot, [[3.9, { opacity: 0, transform: "translateX(6em)", easing: ease }], [4.5, { opacity: 1, transform: "none" }], [6.9, { opacity: 1, transform: "none", easing: ease }], [7.5, { opacity: 1, transform: big }], [10.5, { opacity: 1, transform: big }]]);
      during(one(".t-shade"), 6.9, s.long - .3);
      point([[5.2, W * .55, H * .9], [6.6, card.cx, card.cy]], 6.8);
    }],
    paste: [14, () => {
      const clip = one(".t-clip"), card = at(clip), to = at(one(".t-in")), [tag, text] = one(".t-put").children, ease = "cubic-bezier(.2, .9, .3, 1)";
      const w = e => `${e.scrollWidth}px`, gone = { width: "0px" };
      film(clip, [[.6, { opacity: 0, transform: "translateX(6em)", easing: ease }], [1.2, { opacity: 1, transform: "none" }], [3.5, { opacity: 1, transform: "none", easing: "cubic-bezier(.5, 0, .3, 1)" }], [4.2, { opacity: .9, transform: `translate(${to.x + 7 * em() - card.cx}px, ${to.cy - card.cy}px) scale(.14)` }], [4.35, { opacity: 0, transform: `translate(${to.x + 7 * em() - card.cx}px, ${to.cy - card.cy}px) scale(.14)` }]]);
      keys(3, "\u2318", "V");
      film(tag, [[4.2, gone], [4.22, { width: w(tag) }], [7.1, { width: w(tag) }], [7.12, gone]]);
      film(text, [[4.9, { ...gone, easing: `steps(${text.textContent.length})` }], [6.3, { width: w(text) }], [7.1, { width: w(text) }], [7.12, gone]]);
      keys(6.7, "\u21b5");
      const host = one('[data-row="export"]'); during(host.querySelector(".spin"), 7.3, 10.6); film(host.querySelector(".t-dot"), [[7.3, { opacity: 1 }], [7.5, { opacity: 0 }], [10.6, { opacity: 0 }], [10.9, { opacity: 1 }]]);
    }],
    doc: [13, () => {
      const link = at(one('.t-pane[data-in~="doc"] a')), page = one(".t-page"), doc = one(".t-doc"), W = app.offsetWidth, H = app.offsetHeight;
      const side = new DOMMatrix(getComputedStyle(page).transform).e, down = [...page.querySelectorAll("h4")].map(h => h.offsetTop - 1.6 * em()), most = page.offsetHeight + 2 * em() - page.parentElement.clientHeight;
      const y = down.map(v => -Math.max(0, Math.min(v, most))), put = v => ({ transform: `translate(${side}px, ${v}px)`, easing: "cubic-bezier(.4, 0, .2, 1)" });
      keys(3.6, "\u2318"); point([[2.7, W * .7, H * .85], [4, link.cx, link.cy]], 4.2);
      film(doc, [[4.4, { opacity: 0, transform: "scale(.94) translateY(2em)", easing: "cubic-bezier(.2, .9, .3, 1)" }], [4.95, { opacity: 1, transform: "none" }]]);
      keys(6.8, "d"); keys(9.2, "d");
      film(page, [[7, put(0)], [7.7, put(y[0])], [9.4, put(y[0])], [10.1, put(y[1])]]);
    }],
    note: [16.5, () => {
      const mark = one(".t-mark"), parts = [...mark.getClientRects()], a = app.getBoundingClientRect(), first = parts[0], last = parts.at(-1), room = one(".t-room"), field = one(".t-field"), page = one(".t-page"), wide = one(".t-notes").offsetWidth, below = getComputedStyle(one(".t-notes")).position === "absolute";
      const [x0, y0, x1, y1] = [first.left - a.left, first.top - a.top + first.height * .6, last.right - a.left, last.top - a.top + last.height * .6];
      film(one(".t-notes"), [[.2, { transform: below ? "translateY(102%)" : `translateX(${wide}px)`, easing: "cubic-bezier(.2, .8, .3, 1)" }], [.7, { transform: "none" }]]);
      if (!below) film(page, [[.2, { transform: `translateX(${10.5 * em()}px)`, easing: "cubic-bezier(.2, .8, .3, 1)" }], [.7, { transform: "none" }]]);
      point([[.8, app.offsetWidth * .6, app.offsetHeight * .8], [1.7, x0, y0], [2.9, x1, y1]]);
      film(mark, [[1.7, { backgroundSize: "0% 100%" }], [2.9, { backgroundSize: "100% 100%" }], [12, { backgroundSize: "100% 100%", backgroundPosition: "0 0", opacity: 1 }], [12.3, { backgroundSize: "0% 100%" }]]);
      keys(3.4, "c");
      film(room, [[3.7, { height: "0px", easing: "ease-out" }], [4, { height: `${field.offsetHeight + .9 * em()}px` }], [7.6, { height: `${field.offsetHeight + .9 * em()}px`, easing: "ease-out" }], [7.9, { height: "0px" }]]);
      type(field.querySelector(".t-type"), 4.2, 6.7); keys(7.2, "\u21b5");
      come(one(".t-note"), 7.9); come(one(".t-notes small"), 7.9);
      const [draft, sent] = all(".t-state u"); during(draft, 7.9, 9.7); during(sent, 9.8, 12.2); film(one(".t-state svg"), [[12.3, { opacity: 0 }], [12.6, { opacity: 1 }]]);
      film(one(".t-note"), [[12.3, { boxShadow: "inset 0 0 0 1px #c9851f" }], [12.7, { boxShadow: "inset 0 0 0 1px #2c7a5b" }]]);
      const send = one(".t-send"); film(send, [[7.9, { opacity: .35 }], [8.2, { opacity: 1 }], [9.6, { opacity: 1, transform: "none" }], [9.72, { opacity: 1, transform: "scale(.92)" }], [9.9, { opacity: 1, transform: "none" }], [10.2, { opacity: .55, transform: "none" }]]);
      flip(send.querySelector("s"), send.querySelector("em"), 9.75); keys(9.4, "\u2318", "\u21b5");
      const plan = one('[data-row="plan"]'); during(plan.querySelector(".spin"), 10, 12.1); film(plan.querySelector(".t-dot"), [[10, { opacity: 1 }], [10.2, { opacity: 0 }], [12.1, { opacity: 0 }], [12.4, { opacity: 1 }]]);
      flip(one(".t-swap s"), one(".t-swap b"), 12); flip(one(".t-chart .old"), one(".t-chart .new"), 12);
      film(one(".t-swap b"), [[12, { textShadow: "0 0 0 #2fe99a00" }], [12.3, { textShadow: "0 0 .9em #2fe99a" }], [14, { textShadow: "0 0 .9em #2fe99a00" }]]);
    }],
    find: [15, () => {
      const box = one(".t-find"), hits = all(".t-hit"), looks = all(".t-look"), pick = one(".t-pick"), step = hits[1].offsetTop - hits[0].offsetTop, MOVES = [5.6, 6.8, 8];
      keys(.6, "\u21e7", "\u2318", "F");
      film(one(".t-shade"), [[1.1, { opacity: 0 }], [1.4, { opacity: 1 }], [10.3, { opacity: 1 }], [10.6, { opacity: 0 }]]);
      film(box, [[1.1, { opacity: 0, transform: "scale(.96)", easing: "cubic-bezier(.2, .9, .3, 1)" }], [1.5, { opacity: 1, transform: "none" }], [10.3, { opacity: 1, transform: "none" }], [10.6, { opacity: 0, transform: "scale(.98)" }]]);
      type(box.querySelector(".t-type"), 1.9, 3); hits.forEach((h, i) => come(h, 2.8 + i * .2)); during(pick, 3.4, s.long);
      film(pick, [[MOVES[0], { transform: "none" }], ...MOVES.flatMap((t, i) => [[t, { transform: `translateY(${i * step}px)`, easing: "ease-out" }], [t + .18, { transform: `translateY(${(i + 1) * step}px)` }]])]);
      looks.forEach((l, i) => during(l, i ? MOVES[i - 1] : 3.4, MOVES[i] ?? s.long)); MOVES.forEach(t => keys(t - .2, "\u2303", "J")); keys(9.9, "\u21b5");
      all('[data-in~="find"]').filter(e => e.closest(".t-main")).forEach(e => film(e, [[10.4, { opacity: 1 }], [10.7, { opacity: 0 }]])); all(".t-went").forEach(e => film(e, [[10.5, { opacity: 0 }], [10.8, { opacity: 1 }]]));
      film(one(".t-sel"), [[10.4, { transform: row("plan"), easing: "cubic-bezier(.3, 1.2, .4, 1)" }], [10.9, { transform: row("pi") }]]);
    }],
  };

  const play = name => {
    s.stop(); one(".t-keys").replaceChildren(); now = name; app.dataset.ch = name; list.forEach(b => b.setAttribute("aria-pressed", b.dataset.show === name));
    one(".t-sel").style.transform = row(rows[name]);
    if (calm || !s.seen) return;
    const [length, scene] = scenes[name]; s.long = length;
    all("[data-t]").forEach(e => { const [ch, t] = e.dataset.t.split(" "); if (ch === name) come(e, +t); });
    scene();
    const bar = list.find(b => b.dataset.show === name).lastElementChild, clock = bar.animate([{ transform: "scaleX(0)" }, { transform: "scaleX(1)" }], { duration: s.long * 1000, fill: "both", pseudoElement: "::after" });
    s.runs.push(clock); clock.onfinish = () => play(list[(list.findIndex(b => b.dataset.show === name) + 1) % list.length].dataset.show);
  };
  $("t-list").onclick = e => { const b = e.target.closest("[data-show]"); if (b) play(b.dataset.show); };
}
