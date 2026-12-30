#!/usr/bin/env python3
"""Writes the pages of the site from src/: Chinese here, English in en/.

A text stands in both languages at its place: ⟦中文¦English⟧.
Run it after every change in src/, and commit what it writes.
"""
import pathlib
import re

HERE = pathlib.Path(__file__).resolve().parent
# The release that the download buttons fetch. Change it with every release.
RELEASE = "v0.3.0"
DMG = f"https://github.com/fingergohappy/nekox-macos/releases/download/{RELEASE}/Nekox-{RELEASE}-macos-"
SITE = "https://fingergohappy.github.io/nekox-macos/"
PAIR = re.compile(r"⟦([^⟦⟧¦]*)¦([^⟦⟧¦]*)⟧")
FILES = {"index": "", "keys": "keys.html", "skills": "skills.html"}
PARTS = ("header", "footer", "map", "flow", "hive", "tools")


def read(name):
    return (HERE / "src" / name).read_text(encoding="utf-8")


def main():
    for page, file in FILES.items():
        whole = read("top.html") + read(f"{page}.html") + read("end.html")
        for part in PARTS:
            whole = whole.replace(f"%{part}%", read(f"{part}.html").strip())
        if not (HERE / f"{page}.js").exists():
            whole = whole.replace('<script src="%root%%page%.js"></script>\n', "")
        title, about = read(f"{page}.txt").strip().split("\n")
        for lang in ("zh", "en"):
            text = whole.replace("%title%", title).replace("%about%", about)
            text = PAIR.sub(lambda m: m[1 if lang == "zh" else 2], text)
            values = {
                "lang": "zh-Hans" if lang == "zh" else "en",
                "root": "" if lang == "zh" else "../",
                "css": "home" if page == "index" else "styles",
                "dmg": DMG,
                "page": page,
                "short": lang,
                "url": SITE + ("" if lang == "zh" else "en/") + file,
                "url_zh": SITE + file,
                "url_en": SITE + "en/" + file,
                "site": SITE,
                "other": ("en/" if lang == "zh" else "../") + file,
            }
            for key, value in values.items():
                text = text.replace(f"%{key}%", value)
            left = re.findall(r"[⟦⟧¦]|%[a-z_]+%", text)
            assert not left, f"{page} {lang}: {left[:3]}"
            out = HERE / ("" if lang == "zh" else "en") / f"{page}.html"
            out.parent.mkdir(exist_ok=True)
            out.write_text(text, encoding="utf-8")
            print(out.relative_to(HERE), len(text))


main()
