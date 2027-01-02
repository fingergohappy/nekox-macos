"use strict";
const rail = $("rail"), wins = [...document.querySelectorAll(".win")], tabs = [...$("tabs").children], film = $("film");
/* Wide windows turn the screens sideways, phones scroll them. */
const wide = matchMedia("(min-width: 960px) and (min-height: 600px)");
let at = -1, aim = 0, held = calm;
tabs.forEach(b => { b.dataset.name = b.textContent; });

function go(i) {
  aim = Math.max(0, Math.min(wins.length - 1, i));
  const behavior = calm ? "instant" : "smooth";
  if (wide.matches) rail.scrollTo({ left: aim * innerWidth, behavior }); else wins[aim].scrollIntoView({ behavior });
}
function show(i) {
  at = i;
  wins.forEach((w, n) => w.classList.toggle("on", n === i));
  tabs.forEach((b, n) => { b.classList.toggle("on", n === i); if (n === i) b.setAttribute("aria-current", "true"); else b.removeAttribute("aria-current"); });
  history.replaceState(null, "", i ? "#" + wins[i].id : location.pathname + location.search);
  roll(); errand();
}
let quiet;
function settle() {
  const i = wide.matches ? Math.round(rail.scrollLeft / innerWidth) : wins.findLastIndex(w => w.getBoundingClientRect().top < innerHeight / 2);
  if (i >= 0 && i !== at) show(i);
  clearTimeout(quiet); quiet = setTimeout(() => { aim = at; }, 180);
}
rail.addEventListener("scroll", settle, { passive: true });
addEventListener("scroll", settle, { passive: true });
addEventListener("resize", () => { if (wide.matches) rail.scrollTo({ left: at * innerWidth, behavior: "instant" }); });
document.querySelectorAll(".dock a[href^='#'], .pill a[href^='#'], .skip").forEach(a => { a.onclick = e => { e.preventDefault(); go(wins.findIndex(w => "#" + w.id === a.hash)); }; });

/* ---------- Keys, the wheel, and the key caps ---------- */

function press(k) {
  document.querySelectorAll(`[data-k="${k}"]`).forEach(b => { b.classList.add("down"); setTimeout(() => b.classList.remove("down"), 170); });
  go(aim + ("lj".includes(k) ? 1 : -1));
}
document.addEventListener("click", e => { const b = e.target.closest("[data-k]"); if (b) press(b.dataset.k); });
addEventListener("keydown", e => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  const k = { h: "h", j: "j", k: "k", l: "l" }[codeKey(e)] || { ArrowLeft: "h", ArrowRight: "l" }[e.code] || (wide.matches && { ArrowUp: "k", ArrowDown: "j", PageUp: "k", PageDown: "j" }[e.code]);
  if (k) { e.preventDefault(); press(k); }
  else if (/^Digit[1-9]$/.test(e.code) && !e.shiftKey) go(+e.code[5] - 1);
});
/* One turn of the wheel is one screen, whatever a trackpad sends after it. */
let last = 0, was = 0, moved = 0;
rail.addEventListener("wheel", e => {
  if (!wide.matches || e.ctrlKey || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return;
  e.preventDefault();
  const now = performance.now(), d = Math.abs(e.deltaY);
  if (d > 3 && now - moved > 700 && (now - last > 220 || d > 30 && d > was * 1.5)) { moved = now; go(aim + Math.sign(e.deltaY)); }
  last = now; was = d;
}, { passive: false });

/* ---------- The two ways to work together ---------- */

$("tabs2").onclick = e => {
  const b = e.target.closest("[data-show]"); if (!b) return;
  [...$("tabs2").children].forEach(x => x.setAttribute("aria-pressed", x === b));
  document.querySelectorAll("#skill .alt").forEach(x => x.classList.toggle("on", x.dataset.tab === b.dataset.show));
  document.querySelectorAll("#skill .panel").forEach(p => (p.matches(".on") ? run : rest)(p.firstElementChild)); // from its beginning
};

/* ---------- The app alone does nothing: after it, the engine ---------- */

document.querySelectorAll(".gets a").forEach(a => a.addEventListener("click", () => $("engine").classList.add("next")));
document.querySelectorAll(".shell button").forEach(b => b.onclick = async () => {
  const c = b.previousElementSibling, was = b.dataset.was ||= b.textContent;
  try { await navigator.clipboard.writeText(c.textContent); } catch { getSelection().selectAllChildren(c); document.execCommand("copy"); } // no clipboard without https
  b.textContent = t("已复制", "Copied"); clearTimeout(b.wait); b.wait = setTimeout(() => { b.textContent = was; }, 2400);
});

/* ---------- The film plays while its screen is shown ---------- */

function roll() {
  $("hold").classList.toggle("still", held);
  [film, $("reel")].forEach((f, i) => { if (at === i && !held) f.play().catch(() => { }); else f.pause(); });
}
$("hold").onclick = () => { held = !held; roll(); };
/* What the Mac allows, the phone shows at the same moment. */
const ALLOWED = 4.75;
const answer = () => $("pocket").classList.toggle("done", film.currentTime >= ALLOWED);
film.addEventListener("timeupdate", answer); // only about four times a second
if (film.requestVideoFrameCallback) (function frame() { answer(); film.requestVideoFrameCallback(frame); })();

/* ---------- The work goes on ---------- */

const jobs = [["claude", t("登录页改版", "Login page"), 2531], ["codex", t("补单元测试", "Unit tests"), 1088], ["agy", t("备份脚本", "Backup script"), 312]];
const clock = s => [s / 3600 | 0, (s / 60 | 0) % 60, s % 60].map(n => String(n).padStart(2, "0")).join(":");
$("jobs").insertAdjacentHTML("afterbegin", jobs.map(([p, n]) => `<div class="job"><img src="${root}assets/providers/${p}.png" alt="${p}">${n}<time></time></div>`).join(""));
const tick = () => $("jobs").querySelectorAll("time").forEach((e, i) => { e.textContent = clock(jobs[i][2]++); });
tick(); setInterval(tick, 1000);

/* ---------- The machines: one errand, from Nekox and back ---------- */

const END = 23.4, scene = $("scene"), beams = $("beams"), SVG = "http://www.w3.org/2000/svg";
const span = s => { const [a, b] = s.split("-"); return [+a, b ? +b : END - .8]; };
const ease = p => p < .5 ? 2 * p * p : 1 - 2 * (1 - p) ** 2;
const states = [...scene.querySelectorAll("[data-on]")].map(e => [e, e.dataset.on.split(" ").map(span)]);
const typed = scene.querySelector(".type"), taps = [...scene.querySelectorAll("[data-tap]")];
const node = n => scene.querySelector(`[data-node="${n}"]`);
/* A person sends a blue line: the way, and a tail that grows brighter. An agent sends green dots. */
const TAILS = [0, .5, .3, .14], make = (g, n) => { const e = document.createElementNS(SVG, n); g.append(e); return e; };
const says = [...scene.querySelectorAll(".say")].map(e => {
  const g = make(beams, "g"), [from, to] = e.dataset.way.split(" "), you = e.classList.contains("you");
  g.classList.toggle("you", you);
  const lines = (you ? TAILS : [0]).map(() => { const l = make(g, "path"); l.setAttribute("pathLength", 1); return l; });
  return { e, g, you, lines, dots: [], from, to, target: node(to), at: span(e.dataset.t) };
});

/* The ways run in the lane between the window and the machines, with round corners. */
function route(from, to, em) {
  const box = n => { const e = node(n), left = e.offsetLeft, top = e.offsetTop; return { left, right: left + e.offsetWidth, top, bottom: top + e.offsetHeight, mid: left + e.offsetWidth / 2 }; };
  const nx = box("nx"), lane = (nx.bottom + box("mac").top) / 2;
  const leg = (n, other) => {
    const b = box(n);
    if (n === "ph") return b.bottom > lane ? [[b.right, lane]] : [[b.mid, b.bottom], [b.mid, lane]];
    if (n !== "nx") return [[b.mid, b.top], [b.mid, lane]];
    const x = box(other).mid > b.left ? box(other).mid : b.left + 4 * em;
    return [[x, b.bottom], [x, lane]];
  };
  const pts = [...leg(from, to), ...leg(to, from).reverse()].filter((p, i, a) => !i || Math.hypot(p[0] - a[i - 1][0], p[1] - a[i - 1][1]) > .5);
  let d = "M" + pts[0];
  for (let i = 1; i < pts.length - 1; i++) {
    const [a, b, c] = [pts[i - 1], pts[i], pts[i + 1]], la = Math.hypot(b[0] - a[0], b[1] - a[1]), lc = Math.hypot(c[0] - b[0], c[1] - b[1]), r = Math.min(1.8 * em, la / 2, lc / 2);
    d += `L${b.map((v, k) => v - (v - a[k]) / la * r)}Q${b} ${b.map((v, k) => v + (c[k] - v) / lc * r)}`;
  }
  return d + "L" + pts.at(-1);
}
function survey() {
  if (!scene.offsetWidth) return; // no room to draw; the observer calls again when there is
  const em = parseFloat(getComputedStyle(scene).fontSize);
  says.forEach(w => { const d = route(w.from, w.to, em); w.lines.forEach(l => l.setAttribute("d", d)); w.length = w.lines[0].getTotalLength();
    if (w.you) return;
    w.dots.forEach(c => c.remove());
    const n = Math.round(w.length / Math.max(7, em));
    w.dots = Array.from({ length: n + 1 }, (_, i) => { const c = make(w.g, "circle"), q = w.lines[0].getPointAtLength(i / n * w.length); c.setAttribute("cx", q.x); c.setAttribute("cy", q.y); c.setAttribute("r", Math.max(1.5, .19 * em)); return c; });
  });
}
/* Everything in the figure follows from the time in the story, in seconds. */
function tell(s) {
  states.forEach(([e, spans]) => e.classList.toggle("on", spans.some(([a, b]) => s >= a && s < b)));
  says.forEach(({ e, g, lines, dots, length, at: [a, b] }) => {
    const there = s >= a && s < b + .35, p = ease(Math.min(1, Math.max(0, (s - a) / (b - a)))), out = Math.max(0, (s - b) / .35);
    g.style.opacity = there ? 1 - out : 0;
    e.style.opacity = there ? Math.max(0, Math.min(1, (s - a) / .15, 1 - out * 1.6)) : 0;
    if (!there) return;
    lines.forEach((l, i) => { if (i) { l.style.strokeDasharray = `${TAILS[i]} 3`; l.style.strokeDashoffset = TAILS[i] - p - out * TAILS[i]; } });
    dots.forEach((c, i) => { const behind = p + out * .5 - i / (dots.length - 1); c.style.opacity = behind < 0 ? .2 : Math.max(.2, 1 - behind / .5); });
    const q = lines[0].getPointAtLength(p * length);
    e.style.transform = `translate(${q.x}px, ${q.y}px) translate(-50%, -50%) scale(${Math.min(1, .7 + (s - a) * 2) - out * .2})`;
  });
  scene.querySelectorAll("[data-node]").forEach(e => e.classList.toggle("hit", says.some(w => w.target === e && s >= w.at[1] - .05 && s < w.at[1] + .6)));
  const w = typed.dataset.text; typed.textContent = s < 2 ? w.slice(0, Math.max(0, Math.floor((s - .4) / 1.3 * w.length))) : "";
  taps.forEach(e => e.classList.toggle("down", s > +e.dataset.tap && s < +e.dataset.tap + .3));
}
let story = 0, before = 0, frame = 0;
function play(now) {
  story = (story + Math.min(.1, (now - before) / 1000)) % END; before = now;
  tell(story); frame = requestAnimationFrame(play);
}
function errand() {
  cancelAnimationFrame(frame);
  if (calm) return tell(END - 1);
  if (wins[at].id !== "mesh") return;
  survey(); story = 0; before = performance.now(); frame = requestAnimationFrame(play);
}
new ResizeObserver(survey).observe(scene);

aim = Math.max(0, wins.findIndex(w => "#" + w.id === location.hash));
if (wide.matches) rail.scrollTo({ left: aim * innerWidth, behavior: "instant" });
show(aim);
