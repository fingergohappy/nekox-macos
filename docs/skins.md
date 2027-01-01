# Character Skins

**English** | [简体中文](skins.zh-CN.md)

A skin is a folder in `~/.config/nekox/skins/`. Once it is there, choose it in **Settings → Appearance → Character Skin**.

```text
my-skin/
  skin.json
  claude/      the character for one family of models; also gpt, gemini, deepseek, grok, kimi, qwen
    awake.webp
    work.webp
    work-type-1.webp
    work-type-2.webp
  default/     for all other models, optional
```

A model without a folder gets `default`, and without that the black cat.

`skin.json` has to be at least `{}`. Everything in it is optional:

```json
{ "name": "Name", "author": "Author", "link": "https://…", "license": "License" }
```

## Still pictures

WebP, PNG, GIF or JPEG, on a square canvas with a transparent background. The character sits on the lower edge.

| Name | Where it appears |
|---|---|
| `awake` | The window for a new agent, and in place of any picture below that is missing. **Required** |
| `idle` | Corner of the terminal: nothing to do |
| `work` | Corner of the terminal: working |
| `ask` | Corner of the terminal: waiting for you |
| `done` | Corner of the terminal: done |

480 pixels are best for `awake`, and 144 for the others.

## Actions

An action is a few poses shown one after the other, with nothing in between, and then the still picture again. The files are named `state-action-number`, such as `ask-wave-1.webp` and `ask-wave-2.webp`. The name of the action is up to you, but not a number. Numbers go from 1 to 4.

| Starts with | When it moves | How it plays |
|---|---|---|
| `work-` | All the time | The next pose every 0.5 s |
| `ask-` | When it starts to wait for you, then every 20 s | All poses twice, 0.18 s each |
| `done-` | Once, when the work is done | 0.16 s each, the last one 0.7 s |
| `idle-` | Every 30 to 60 s | 0.2 s each, the last one 0.45 s |
| `awake-` | Once, after the window for a new agent opens | 0.16 s each |

- **Alignment**: use the same canvas as the still picture of that state. What does not move has to be the same pixel for pixel, or the whole character shakes.
- **More room**: the canvas can be larger, in the same proportions as the still picture and with the character at the same size in pixels. The middle of the lower edge stays in place, and it can be up to 1.5 times as high as the still picture.
- **Several actions**: one of them is picked at random each time. For `work` it is always the first by name.
- **Still picture**: an action goes only with the picture of its state without a number, such as `work-type-1` with `work`. Without `work` nothing moves. If `work.webp` and `work-2.webp` take turns at random, only the first moves.
- **To drop an action**: delete its pictures.

Without poses, or if one of them cannot be read, only the still picture is shown. Nothing moves while you type, while the character is out of sight, or after you have been away for a minute. Turning off Animation, or turning on Reduce Motion in macOS, stops it too.
