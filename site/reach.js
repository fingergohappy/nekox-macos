"use strict";
/* The keyboard: a recording of the app, and the key caps that go down with its keys. */
const KEYS = {
  zh: [[1.72, "Tab"], [4.74, "enter"], [11.27, "alt h"]],
  en: [[1.77, "Tab"], [4.84, "enter"], [11.64, "alt h"]],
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
  if (calm) reel.addEventListener("loadedmetadata", () => { reel.currentTime = keys.find(k => k[1] === "Tab")[0] + 1.6; });
}
