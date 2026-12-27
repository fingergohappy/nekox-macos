"use strict";
/* The keyboard: a recording of the app, and the key caps that go down with its keys. */
const KEYS = {
  zh: [[1.38, "j"], [3.24, "Tab"], [6.11, "enter"], [12.96, "alt h"], [14.41, "Tab"]],
  en: [[1.36, "j"], [3.2, "Tab"], [6.07, "enter"], [13.14, "alt h"], [14.54, "Tab"]],
}; // [second, keys] of the recordings
{
  const reel = $("reel"), keys = KEYS[t("zh", "en")], cap = k => document.querySelector(`.caps [data-cap="${k}"]`);
  let was = 0;
  const watch = () => {
    const now = reel.currentTime;
    if (now < was) was = 0; // from the beginning again
    for (const [at, names] of keys) if (at > was && at <= now) for (const n of names.split(" ")) { const c = cap(n); c.classList.add("down"); setTimeout(() => c.classList.remove("down"), 420); }
    was = now;
    if (!reel.paused) requestAnimationFrame(watch);
  };
  reel.addEventListener("play", watch); if (!reel.paused) watch();
  if (calm) {
    const still = () => { reel.currentTime = keys.find(k => k[1] === "Tab")[0] + 1.6; };
    if (reel.readyState) still(); else reel.addEventListener("loadedmetadata", still, { once: true });
  }
}
