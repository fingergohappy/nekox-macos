{
/* ---------- The keyboard ---------- */

const side = t("在侧边栏里", "In the sidebar"), any = t("在哪都能用", "Anywhere");
const layers = [
  { id: "", name: t("直接按", "No modifier"), where: side, keys: { j: t("下一个", "Next"), k: t("上一个", "Previous"), l: t("打开", "Open"), h: t("折叠", "Fold"), enter: t("打开并聚焦终端", "Open in terminal"), space: t("标为已读", "Mark as read"), tab: t("下一个待办", "Next to-do"), t: t("后台打开", "New tab"), z: t("收起展开", "Fold"), d: t("派单关系", "Graph"), p: t("置顶", "Pin"), r: t("重命名", "Rename"), n: t("新窗口", "Window"), a: t("全部", "All"), b: t("待办", "To do"), w: t("工作中", "Working"), s: t("显隐 shell", "Shells"), f: t("换主机", "Host"), o: t("按状态排", "By state"), y: t("复制 ID", "Copy ID"), c: t("收起子级", "Children"), g: t("到顶部", "Top"), "/": t("搜索", "Search") } },
  { id: "shift", name: "⇧", where: side, keys: { a: t("用模板开", "Template"), z: t("全部折叠", "Fold all"), p: t("持久化", "Persist"), r: t("改窗口名", "Rename"), n: t("新会话", "Session"), g: t("到底部", "Bottom"), t: t("换主题", "Theme"), k: t("杀进程", "Kill"), m: t("静音", "Mute"), h: t("看隐藏的", "Hidden"), x: t("隐藏", "Hide"), "/": t("速查表", "Help") } },
  { id: "meta", name: "⌘", where: any, keys: { j: t("下一个", "Next"), k: t("上一个", "Previous"), f: t("快速跳转", "Jump"), g: t("派单关系", "Graph"), t: t("新终端", "Terminal"), w: t("关标签", "Close"), e: t("侧边栏", "Sidebar"), b: t("禅模式", "Zen"), u: t("上翻页", "Page up"), d: t("下翻页", "Page dn"), y: t("复制 ID", "Copy ID"), ",": t("设置", "Settings") } },
  { id: "shift+meta", name: "⇧⌘", where: any, keys: { f: t("跨机搜索", "Search"), h: t("历史续聊", "History"), j: t("待办", "To Do"), p: t("持久化", "Persist") } },
  { id: "ctrl+alt", name: "⌃⌥", where: t("分屏和终端", "Splits and terminal"), keys: { e: t("挑文字", "Pick text"), v: t("左右分屏", "Columns"), s: t("上下分屏", "Rows"), h: t("去左边", "Left"), j: t("去下边", "Down"), k: t("去上边", "Up"), l: t("去右边", "Right"), p: t("拉进来", "Pull in"), b: t("移出去", "Move out"), z: t("缩放", "Zoom"), q: t("关分屏", "Close") } },
  { id: "alt", name: "⌥", where: any, keys: { space: t("临时终端，在任何应用里都能滑出来", "Quick terminal, over any app"), h: t("侧边栏", "Sidebar"), l: t("终端", "Terminal"), "[": t("收窄", "Narrow"), "]": t("加宽", "Widen"), "=": t("复原", "Reset"), "\\": t("禅模式", "Zen") } },
  { id: "copy", name: t("复制模式", "Copy mode"), where: t("按 ⌥⌘Y 进入之后", "After ⌥⌘Y"), keys: { h: t("左", "Left"), j: t("下", "Down"), k: t("上", "Up"), l: t("右", "Right"), w: t("下个词", "Word"), b: t("上个词", "Back"), e: t("词尾", "End"), "0": t("行首", "Start"), g: t("到开头", "Top"), v: t("选择", "Select"), o: t("换一头", "Swap"), "/": t("搜索", "Search"), n: t("下一处", "Next"), y: t("复制", "Copy"), enter: t("复制", "Copy"), space: t("开始选择", "Start selecting"), q: t("退出", "Leave"), esc: t("退出", "Leave") } },
];
const pre = l => l.id && l.id !== "copy" ? l.name : "";
const plan = [
  [["esc", "esc"], ..."1234567890-=".split("").map(k => [k, k]), ["del", "⌫", 8]],
  [["tab", "tab", 6], ..."qwertyuiop[]".split("").map(k => [k, k]), ["\\", "\\", 6]],
  [["caps", "⇪", 7], ..."asdfghjkl;'".split("").map(k => [k, k]), ["enter", "↵", 9]],
  [["shift", "⇧", 9], ..."zxcvbnm,./".split("").map(k => [k, k]), ["shift", "⇧", 11]],
  [["ctrl", "⌃", 5], ["alt", "⌥", 5], ["meta", "⌘", 6], ["space", "space", 25], ["meta", "⌘", 6], ["alt", "⌥", 5], ["fn", "fn", 4], ["ctrl", "⌃", 4]],
];
const show = { enter: "↵", space: "Space", tab: "Tab" };
let layer = layers[0], held = false;

function drawBoard(l, hot) {
  layer = l;
  $("layers").innerHTML = layers.map(x => `<button type="button" role="tab" aria-selected="${x === l}" class="key${x === l ? " on" : ""}" data-l="${x.id}">${x.name}</button>`).join("");
  const mods = l.id.split("+");
  $("board").innerHTML = plan.flat().map(([k, cap, w = 4]) => {
    const d = l.keys[k], m = mods.includes(k);
    return `<${d ? 'button type="button"' : "span"} class="k${d ? " use" : ""}${m ? " mod" : ""}${hot === k ? " down" : ""}" style="grid-column:span ${w}" data-k="${esc(k)}"><b>${esc(cap.length === 1 ? cap.toUpperCase() : cap)}</b>${d ? `<small>${d}</small>` : ""}</${d ? "button" : "span"}>`;
  }).join("");
  $("klist").innerHTML = Object.entries(l.keys).map(([k, d]) => `<li><kbd class="cap">${pre(l)}${esc(show[k] || (pre(l) ? k.toUpperCase() : k))}</kbd>${d}</li>`).join("");
  $("say").textContent = l.id === "meta" ? t("另外 ⌃Tab 在最近两个 agent 之间来回切。", "And ⌃Tab goes back and forth between the last two agents.") : t(`${l.where}：${Object.keys(l.keys).length} 个键。按住修饰键，或者点上面切换。`, `${l.where}: ${Object.keys(l.keys).length} keys. Hold a modifier, or click one above.`);
}
$("layers").onclick = e => { const b = e.target.closest("[data-l]"); if (b) { const id = b.dataset.l; drawBoard(layers.find(l => l.id === id)); $("layers").querySelector(".on").focus({ preventScroll: true }); } };
function tapKey(k) {
  for (const el of $("board").querySelectorAll(".k")) if (el.dataset.k === k) { el.classList.add("down"); setTimeout(() => el.classList.remove("down"), 160); }
  if (layer.keys[k]) $("say").textContent = `${pre(layer)}${show[k] || (pre(layer) ? k.toUpperCase() : k)}${t("：", ": ")}${layer.keys[k]}`;
}
$("board").onclick = e => { const b = e.target.closest(".use"); if (b) tapKey(b.dataset.k); };
let boardSeen = false;
const seen2 = new IntersectionObserver(es => { boardSeen = es[0].isIntersecting; }, { threshold: .4 });
seen2.observe($("keys"));

/* ---------- Real key presses ---------- */

const sift = $("sift");
addEventListener("keydown", e => {
  const on = document.activeElement;
  if (on === $("pad")) { padKey(e); return; }
  if (on === sift) { if (e.key === "Escape") { sift.value = ""; sheet(); sift.blur(); } return; }
  const k = codeKey(e), free = on === document.body || $("layers").contains(on) && k !== "enter" && k !== "space" && k !== "tab";
  const id = [e.ctrlKey && "ctrl", e.altKey && "alt", e.shiftKey && "shift", e.metaKey && "meta"].filter(Boolean).join("+");
  if (k === "/" && !id && free && !boardSeen) { e.preventDefault(); sift.focus(); return; }
  if (!boardSeen || !free) return;
  const l = layers.find(x => x.id === id);
  if (l && id && l !== layer) { held = true; drawBoard(l); }
  if (k && (l === layer || !id && layer.id === "copy")) tapKey(k);
});
addEventListener("keyup", e => { if (held && !(e.shiftKey || e.metaKey || e.altKey || e.ctrlKey)) { held = false; drawBoard(layers[0]); } });

/* ---------- The full list, as in the app's own cheat sheet ---------- */

const list = [
  [t("侧边栏", "Sidebar"), [["j k", t("下一个 / 上一个，右边跟着预览", "Next / previous, with a preview")], ["g G", t("到顶部 / 到底部", "Top / bottom")], ["↵ l", t("打开，并把焦点给终端", "Open and focus the terminal")], ["t", t("在后台打开一个标签", "Open in a background tab")], ["Tab", t("进入下一个待办 agent", "Enter the next agent that needs you")], ["Space", t("标为已读；在分组上是折叠", "Mark as read; folds a group")], ["1 … 9", t("直达第 1 到第 9 个", "Go to number 1 to 9")], ["z h", t("折叠 / 展开，z 先收子 agent", "Fold / unfold, z the subagents first")], ["Z", t("全部折叠 / 展开", "Fold / unfold everything")], ["c", t("展开 / 收起子 agent", "Show / hide subagents")], ["a b w", t("全部 / 待办 / 工作中", "All / To Do / Working")], ["f", t("只看某台机器", "One machine at a time")], ["o", t("按机器分组 / 按状态排", "Group by machine / sort by state")], ["s", t("显示 / 隐藏普通 shell", "Show / hide plain shells")]]],
  [t("管理 agent", "Manage agents"), [["n N", t("新建 window / session", "New window / session")], ["A", t("用模板或 agent 开新窗口", "New window from a template or agent")], ["r R", t("改显示名 / 改窗口名", "Rename it / its window")], ["p P", t("置顶 / 重启后自动恢复", "Pin / restore after a reboot")], ["d", t("看派单关系图", "Show who works for whom")], ["y", t("复制 pane ID", "Copy the pane ID")], ["x", t("向它发一个 Esc", "Send it Esc")], ["K", t("结束整个进程树，会先问", "Kill the process tree, asks first")], ["M", t("静音通知", "Mute its notifications")], ["X u", t("隐藏 / 撤销", "Hide / undo")], ["H v", t("看隐藏的 / 管理隐藏规则", "Peek at hidden ones / edit the rules")], ["⌃R", t("强制刷新", "Refresh")], ["T", t("换主题", "Change the theme")], ["?", t("速查表", "Cheat sheet")]]],
  [t("在哪都能用", "Anywhere"), [["⌘J ⌘K", t("侧边栏下一个 / 上一个，焦点留在终端", "Next / previous, focus stays in the terminal")], ["⌃Tab", t("回到上一个 agent", "Back to the last agent")], ["⌘F", t("快速跳转", "Quick jump")], ["⇧⌘J", t("待办：未读和待确认的 agent", "To Do: unread and waiting agents")], ["⇧⌘F", t("所有机器一起搜", "Search every machine")], ["⇧⌘H", t("搜索历史会话并继续", "Find an old session and resume it")], ["⌘G", t("派单关系图", "Dispatch graph")], ["⌘E ⌥H", t("焦点到侧边栏", "Focus the sidebar")], ["⌥L", t("焦点到终端", "Focus the terminal")], ["⌘B", t("禅模式，收起侧边栏", "Zen mode, hides the sidebar")], ["⌥[ ⌥] ⌥=", t("侧边栏收窄 / 加宽 / 复原", "Sidebar narrower / wider / reset")], ["⌥Space", t("临时终端，在任何应用里都能用", "Quick terminal, from any app")], ["⌥⇧Space", t("语音，短按开始或结束，按住说话；先在设置里打开，要有 Gemini key", "Voice: press to start or stop, hold to talk. Turn it on in Settings; it needs a Gemini key")], ["⇧⌘P", t("重启后自动恢复这个 agent", "Restore this agent after a reboot")], ["⌘,", t("设置", "Settings")]]],
  [t("标签和分屏", "Tabs and splits"), [["⌘T", t("新终端标签", "New terminal tab")], ["⌘W", t("关标签或分屏，后台的 agent 不会停", "Close the tab or split, agents go on")], ["⌘← ⌘→", t("上一个 / 下一个标签", "Previous / next tab")], ["⌘1 … ⌘9", t("直达第 1 到第 9 个标签", "Go to tab 1 to 9")], ["⌃⌥V ⌃⌥S", t("左右分屏 / 上下分屏", "Split into columns / rows")], ["⌃⌥H J K L", t("去左、下、上、右边的分屏", "Go left, down, up, right")], ["⌃⌥Z", t("放大当前分屏 / 还原", "Zoom the split / back")], ["⌃⌥P", t("把别的 pane 拉进来并排", "Pull another pane in")], ["⌃⌥B", t("移出到别的窗口", "Move it out to a window")], ["⌃⌥Q", t("关掉当前分屏", "Close the split")]]],
  [t("终端里", "In the terminal"), [["⌘U ⌘D", t("向上 / 向下翻页", "Page up / down")], ["⌘Y", t("复制当前 pane ID", "Copy the pane ID")], ["⌘V", t("粘贴；是图片就传到那台机器", "Paste; a picture goes to that machine")], ["⌃⌥E", t("挑出网址、路径、词或行，复制或填进终端", "Pick an address, path, word or line to copy or insert")], ["⌥⌘Y", t("进复制模式", "Start copy mode")], ["h j k l", t("复制模式：移动", "Copy mode: move")], ["w b e", t("复制模式：按词跳", "Copy mode: by words")], ["v V ⌃V", t("复制模式：按字、按行、按块选", "Copy mode: characters, lines, block")], ["/ ? n N", t("复制模式：搜索", "Copy mode: search")], ["y ↵", t("复制模式：复制", "Copy mode: copy")], ["q Esc", t("复制模式：退出", "Copy mode: leave")]]],
  [t("Markdown 文档", "Markdown documents"), [["⌘O", t("打开当前 agent 的文档", "Open a document of this agent")], ["j k", t("下一段 / 上一段", "Next / previous paragraph")], ["d u", t("向下 / 向上翻半页", "Half a page down / up")], ["gg G", t("开头 / 结尾", "Start / end")], ["]] [[", t("下一个 / 上一个标题", "Next / previous heading")], ["/ n N", t("搜索，下一处 / 上一处", "Search, next / previous match")], ["i e", t("用 vim 键编辑", "Edit with vim keys")], ["c", t("给选中的文字或这一段写批注", "Write a note on the selection or paragraph")], ["n N", t("没在搜索时：下一条 / 上一条批注", "When not searching: next / previous note")], ["e x", t("改 / 删选中的批注", "Edit / delete the selected note")], ["⌘↵", t("把批注发给 agent", "Send the notes to the agent")], [":w :q :wq", t("保存、关闭", "Save, close")], ["E", t("用你自己的 Neovim 打开", "Open in your own Neovim")], ["gt gT", t("下一个 / 上一个标签", "Next / previous tab")]]],
];
function sheet() {
  const q = sift.value.trim().toLowerCase();
  let n = 0;
  $("sheet").innerHTML = list.map(([name, rows]) => {
    const hit = rows.filter(([k, d]) => !q || `${name} ${k} ${d}`.toLowerCase().includes(q)); n += hit.length;
    return hit.length ? `<section><h3>${name}</h3><dl>${hit.map(([k, d]) => `<div><dt>${k.split(" ").map(x => x === "…" ? "…" : `<kbd>${esc(x)}</kbd>`).join("")}</dt><dd>${d}</dd></div>`).join("")}</dl></section>` : "";
  }).join("");
  $("empty").hidden = n > 0;
}
sift.oninput = sheet;
sheet();

/* ---------- Copy mode: a small vim over the output of a terminal ---------- */

const text = `❯ go test ./internal/order
--- FAIL: TestExport/no_limit (0.04s)
    export_test.go:88: want 1000 rows, got 48213
    hint: add a LIMIT, see docs/api.md#paging
FAIL    example.com/shop/internal/order  0.412s

❯ git log --oneline -4
9f3c2ab fix(order): use one time zone in exports
41d0e7c feat(order): export orders as CSV
c08b5fa test(order): cover empty months
7be1190 chore: bump go to 1.25
❯ `.split("\n");
const v = { y: 11, x: 2, sel: "", ay: 0, ax: 0, ask: null, find: "", msg: "", key: "" };
const kind = c => !c || /\s/.test(c) ? 0 : /[\w\u4e00-\u9fff]/.test(c) ? 1 : 2;
const last = y => Math.max(0, text[y].length - 1);
const cells = text.flatMap((l, y) => [...(l || " ")].map((c, x) => ({ y, x, k: kind(c) })));
const pos = () => cells.findIndex(c => c.y === v.y && c.x === v.x);
const go = c => { if (c) { v.y = c.y; v.x = c.x; } };
const starts = i => cells[i].k && (!cells[i - 1] || cells[i - 1].y !== cells[i].y || cells[i - 1].k !== cells[i].k);
const ends = i => cells[i].k && (!cells[i + 1] || cells[i + 1].y !== cells[i].y || cells[i + 1].k !== cells[i].k);
function scan(test, d) { for (let i = pos() + d; i >= 0 && i < cells.length; i += d) if (test(i)) return cells[i]; }
function hunt(d) {
  const q = v.find.toLowerCase(); if (!q) return;
  const all = text.flatMap((l, y) => { const o = []; for (let x = l.toLowerCase().indexOf(q); x >= 0; x = l.toLowerCase().indexOf(q, x + 1)) o.push({ y, x }); return o; });
  if (!all.length) { v.msg = t(`没找到 ${v.find}`, `${v.find} not found`); return; }
  const after = h => h.y > v.y || h.y === v.y && h.x > v.x, before = h => h.y < v.y || h.y === v.y && h.x < v.x;
  go(d > 0 ? all.find(after) || all[0] : all.filter(before).pop() || all[all.length - 1]);
}
function picked(y, x) {
  if (!v.sel) return false;
  const [a, b] = v.ay < v.y || v.ay === v.y && v.ax <= v.x ? [[v.ay, v.ax], [v.y, v.x]] : [[v.y, v.x], [v.ay, v.ax]];
  if (y < a[0] || y > b[0]) return false;
  if (v.sel === "V") return true;
  if (v.sel === "B") return x >= Math.min(v.ax, v.x) && x <= Math.max(v.ax, v.x);
  return (y > a[0] || x >= a[1]) && (y < b[0] || x <= b[1]);
}
const grab = () => text.map((l, y) => [...l].filter((_, x) => picked(y, x)).join("")).filter((l, y) => l || v.sel === "V" && picked(y, 0)).join("\n");
const mode = m => { if (v.sel === m) v.sel = ""; else { if (!v.sel) { v.ay = v.y; v.ax = v.x; } v.sel = m; } };
const vkeys = {
  h() { v.x = Math.max(0, v.x - 1); }, l() { v.x = Math.min(last(v.y), v.x + 1); },
  j() { v.y = Math.min(text.length - 1, v.y + 1); v.x = Math.min(v.x, last(v.y)); }, k() { v.y = Math.max(0, v.y - 1); v.x = Math.min(v.x, last(v.y)); },
  w() { go(scan(starts, 1)); }, b() { go(scan(starts, -1)); }, e() { go(scan(ends, 1)); },
  0() { v.x = 0; }, "^"() { v.x = Math.max(0, text[v.y].search(/\S/)); }, $() { v.x = last(v.y); },
  g() { v.y = v.x = 0; }, G() { v.y = text.length - 1; v.x = 0; },
  "⌃D"() { for (let i = 0; i < 6; i++) vkeys.j(); }, "⌃U"() { for (let i = 0; i < 6; i++) vkeys.k(); },
  v() { mode("v"); }, V() { mode("V"); }, "⌃V"() { mode("B"); },
  o() { if (v.sel) [v.y, v.x, v.ay, v.ax] = [v.ay, v.ax, v.y, v.x]; },
  "/"() { v.ask = ""; v.dir = 1; }, "?"() { v.ask = ""; v.dir = -1; }, n() { hunt(v.dir || 1); }, N() { hunt(-(v.dir || 1)); },
  y() { const got = grab(); if (!got) { v.msg = t("先按 v 选一段", "Press v and select first"); return; } v.msg = t("已复制：", "Copied: ") + (got.length > 34 ? got.trim().slice(0, 34) + "…" : got.trim()); v.sel = ""; return got; },
  };
function drawPad() {
  const q = v.find.toLowerCase();
  $("lines").innerHTML = text.map((l, y) => {
    const low = l.toLowerCase(), hot = new Set();
    if (q) for (let x = low.indexOf(q); x >= 0; x = low.indexOf(q, x + 1)) for (let i = 0; i < q.length; i++) hot.add(x + i);
    let h = "", was = "", buf = "";
    const flush = () => { h += was ? `<span class="${was}">${esc(buf)}</span>` : esc(buf); buf = ""; };
    [...(l || " "), ...(y === v.y && v.x >= l.length && l ? [" "] : [])].forEach((c, x) => {
      const k = y === v.y && x === v.x ? "c" : picked(y, x) ? "s" : hot.has(x) ? "f" : "";
      if (k !== was) { flush(); was = k; } buf += c;
    });
    flush();
    return `<p class="${/FAIL/.test(l) ? "bad" : /^❯/.test(l) ? "cmd" : ""}">${h}</p>`;
  }).join("");
  $("mode").innerHTML = v.ask !== null ? `<b>${v.dir > 0 ? "/" : "?"}${esc(v.ask)}<u></u></b>`
    : `<b>${{ "": t("复制模式", "COPY"), v: t("选择", "SELECT"), V: t("按行选择", "LINES"), B: t("按块选择", "BLOCK") }[v.sel]}</b><span>${esc(v.msg)}</span><kbd>${esc(v.key) || "⌥⌘Y"}</kbd>`;
}
function vpress(k) {
  v.key = k; v.msg = "";
  let out;
  if (v.ask !== null) {
    if (k === "↵") { v.find = v.ask; v.ask = null; hunt(v.dir); }
    else if (k === "esc") v.ask = null;
    else if (k === "⌫") v.ask = v.ask.slice(0, -1);
    else if ([...k].length === 1) v.ask += k;
  } else if (k === "↵") out = vkeys.y();
  else if (k === "q" || k === "esc") { v.sel = ""; v.find = ""; v.y = text.length - 1; v.x = 2; v.msg = t("退出了，⌥⌘Y 再进来", "You left. ⌥⌘Y comes back"); }
  else if (vkeys[k]) out = vkeys[k]();
  drawPad();
  return out;
}
function mine(k) {
  vstop();
  const got = vpress(k);
  if (got && navigator.clipboard) navigator.clipboard.writeText(got).catch(() => {});
}
function padKey(e) {
  if (e.metaKey || e.altKey) return;
  if (e.key === "Tab") return;
  const k = e.ctrlKey ? { KeyV: "⌃V", KeyD: "⌃D", KeyU: "⌃U", KeyC: "esc" }[e.code] : { Enter: "↵", Escape: "esc", Backspace: "⌫", ArrowLeft: "h", ArrowDown: "j", ArrowUp: "k", ArrowRight: "l", " ": v.ask === null ? "v" : " " }[e.key] || (v.ask === null && e.code.startsWith("Key") ? (e.shiftKey ? e.code[3] : e.code[3].toLowerCase()) : e.key);
  if (!k || [...k].length > 1 && !/^(⌃.|esc)$/.test(k)) return;
  e.preventDefault(); mine(k);
}
$("vk").innerHTML = ["h", "j", "k", "l", "w", "b", "e", "0", "$", "g", "G", "v", "V", "⌃V", "o", "n", "N", "y", "q"].map(k => `<button type="button" data-v="${k}" aria-label="${k}"><kbd class="cap">${k}</kbd></button>`).join("");
$("vk").onclick = e => { const b = e.target.closest("[data-v]"); if (b) mine(b.dataset.v); };
// The line under the mouse is drawn again, so the focus has to be set by hand.
$("pad").onmousedown = e => { e.preventDefault(); vstop(); $("pad").focus({ preventScroll: true }); };
const vtour = [["/", 700], ["l", 170], ["i", 170], ["m", 170], ["i", 170], ["t", 500], ["↵", 1000], ["n", 1100], ["v", 700], ["e", 450], ["w", 450], ["w", 450], ["w", 450], ["e", 900], ["y", 2200], ["G", 700], ["k", 300], ["k", 300], ["k", 700], ["V", 700], ["j", 500], ["y", 2200], ["g", 800], ["w", 260], ["w", 260], ["w", 260], ["w", 500], ["b", 260], ["b", 900], ["⌃V", 700], ["j", 350], ["j", 350], ["l", 180], ["l", 180], ["l", 180], ["l", 900], ["y", 2200], ["G", 1200]];
let vid = 0, von = false, vseen = false;
const seen4 = new IntersectionObserver(es => { vseen = es[0].isIntersecting; }, { threshold: .5 });
seen4.observe($("pad"));
function vstop() {
  // Whoever takes over from the picture or the demo starts without a selection or a half-typed search.
  if (von || !vid) { Object.assign(v, { y: text.length - 1, x: 2, sel: "", ask: null, find: "", msg: "", key: "" }); drawPad(); }
  vid++;
  if (von) { von = false; $("vplay").textContent = t("自动演示", "Play"); }
}
async function vgo() {
  const id = ++vid; von = true; $("vplay").textContent = t("停下，我来", "Stop, let me");
  while (id === vid) {
    Object.assign(v, { y: 11, x: 2, sel: "", ask: null, find: "", msg: "", key: "" }); drawPad(); await nap(700);
    for (const [k, ms] of vtour) {
      while (!vseen && id === vid) await nap(300);
      if (id !== vid) return;
      vpress(k); await nap(ms);
    }
  }
}
$("vplay").onclick = () => { if (von) vstop(); else vgo(); };
vkeys.g(); v.find = "limit"; hunt(1); hunt(1); v.sel = "v"; v.ay = v.y; v.ax = v.x; vkeys.e(); drawPad();

drawBoard(layers[0]);
if (!calm) setTimeout(() => { if (!vid) vgo(); }, 1200);
}
