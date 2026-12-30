#!/usr/bin/env python3
"""Writes the pages of the site from src/: Chinese here, English in en/.

A text stands in both languages at its place: ⟦中文¦English⟧.
Run it after every change in src/, and commit what it writes.
"""
import datetime
import html
import pathlib
import re
import sys

HERE = pathlib.Path(__file__).resolve().parent
# The release that the download buttons fetch. Change it with every release.
RELEASE = "v0.3.0"
# The day on which the privacy policy goes online, as 2026-12-31. Nothing is built without it.
# Change it whenever src/privacy.zh.md and src/privacy.en.md change.
POLICY_DATE = "2026-12-30"
DMG = f"https://github.com/fingergohappy/nekox-macos/releases/download/{RELEASE}/Nekox-{RELEASE}-macos-"
SITE = "https://fingergohappy.github.io/nekox-macos/"
PAIR = re.compile(r"⟦([^⟦⟧¦]*)¦([^⟦⟧¦]*)⟧")
FILES = {"index": "", "keys": "keys.html", "skills": "skills.html", "privacy": "privacy.html"}
PARTS = ("header", "footer", "map", "flow", "hive", "tools")


def read(name):
    return (HERE / "src" / name).read_text(encoding="utf-8")


def policy(lang, day):
    """The privacy policy as HTML. Its text stands in src/ word for word, in the little Markdown that it needs."""
    date = f"{day.year} 年 {day.month} 月 {day.day} 日" if lang == "zh" else f"{day:%B} {day.day}, {day.year}"
    text = read(f"privacy.{lang}.md")
    assert text.count("〔生效日期〕") == 1, f"privacy.{lang}.md: the place of the date"
    text = html.escape(text.replace("〔生效日期〕", date), quote=False)
    text = re.sub(r"`([^`\n]+)`", r"<code>\1</code>", text)
    text = re.sub(r"[\w.]+@[\w.]+\w", r'<a href="mailto:\g<0>">\g<0></a>', text)
    out = []
    for block in text.strip().split("\n\n"):
        lines = block.split("\n")
        if all(line.startswith("- ") for line in lines):
            out += ["<ul>", *(f"<li>{line[2:]}</li>" for line in lines), "</ul>"]
        elif block.startswith("### "):
            out.append(f"<h1>{block[4:]}</h1>")
        elif block.startswith("**") and block.endswith("**"):
            out.append(f"<h2>{block[2:-2]}</h2>")
        else:
            out.append(f"<p>{block}</p>")
    done = "\n".join(out)
    left = re.findall(r"\*\*|`|〔|^#.*|<p>- ", done, re.M)
    assert not left, f"privacy.{lang}.md: {left[:3]}"
    return done


def main():
    try:
        day = datetime.date.fromisoformat(POLICY_DATE)
    except ValueError:
        sys.exit("build.py: set POLICY_DATE to the day on which the privacy policy goes online, as 2026-12-31")
    for page, file in FILES.items():
        whole = read("top.html") + read(f"{page}.html") + read("end.html")
        for part in PARTS:
            whole = whole.replace(f"%{part}%", read(f"{part}.html").strip())
        if not (HERE / f"{page}.js").exists():
            whole = whole.replace('<script src="%root%%page%.js"></script>\n', "")
        if page == "privacy":  # to be read in peace: no scripts, no animations
            whole = re.sub(r"<script.*?</script>\n|<noscript>.*?</noscript>\n|.*flow\.css.*\n", "", whole)
        title, about = read(f"{page}.txt").strip().split("\n")
        for lang in ("zh", "en"):
            text = whole.replace("%policy%", policy(lang, day) if page == "privacy" else "")
            text = text.replace("%title%", title).replace("%about%", about)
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
