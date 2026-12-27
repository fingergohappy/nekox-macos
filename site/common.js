"use strict";
const $ = id => document.getElementById(id);
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
const root = document.documentElement.dataset.root, english = document.documentElement.lang === "en";
/* The text of this page's language. */
const t = (zh, en) => english ? en : zh;
const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const nap = ms => new Promise(r => setTimeout(r, ms));
/* Keys go by their position, so that an input method doesn't get in the way. */
const codeKey = e => e.code.startsWith("Key") ? e.code[3].toLowerCase() : { Space: "space", Enter: "enter", Tab: "tab", Escape: "esc", Comma: ",", Slash: "/", Backslash: "\\", Digit0: "0", BracketLeft: "[", BracketRight: "]", Equal: "=" }[e.code];
/* The other language opens at the same place. */
$("lang").onclick = () => { $("lang").hash = location.hash; };
