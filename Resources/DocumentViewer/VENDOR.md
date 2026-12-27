# Libraries of the document viewer

All of it ships inside the app. Nothing is loaded from the network at run time, and the page may not load anything either (see `index.html` and `DocumentPage.swift`). KaTeX and Mermaid are read from the disk only when a document has formulas or diagrams, and CodeMirror only when the user edits one.

The files come from the packages on the npm registry (`npm pack <package>@<version>`). The licenses are in `licenses/`.

| File in `vendor/` | Package | License | Bytes | Changes |
| :--- | :--- | :--- | ---: | :--- |
| `markdown-it.min.js` | markdown-it 15.2.1 | MIT | 105,441 | `dist/browser/markdown-it.umd.min.js` without the source map comment |
| `markdown-it-footnote.min.js` | markdown-it-footnote 4.1.0 | MIT | 5,788 | unchanged |
| `texmath.js` | markdown-it-texmath 1.0.0 | MIT | 14,071 | unchanged |
| `highlight.min.js` | @highlightjs/cdn-assets 11.13.0 | BSD-3-Clause | 137,589 | unchanged |
| `purify.min.js` | dompurify 3.5.2 | MPL-2.0 OR Apache-2.0 | 33,228 | without the source map comment |
| `katex.min.js` | katex 0.19.3 | MIT | 273,249 | unchanged |
| `katex.min.css` | katex 0.19.3 | MIT | 22,659 | only the WOFF2 fonts |
| `mermaid.min.js` | mermaid 13.0.0 | MIT | 2,661,855 | unchanged |
| `codemirror.min.js` | CodeMirror 6 with @replit/codemirror-vim 6.4.0, see below | MIT | 502,439 | built from `scripts/document-editor` |
| `fonts/` (20 files) | katex 0.19.3 | MIT | 259,792 | unchanged |

## CodeMirror

It comes only as modules, so `scripts/document-editor` makes one file of those that the editor needs. The lock file there has every version and the hash of its package. To build it again: `npm ci --ignore-scripts && npm run build` in that directory. The same versions give the same bytes.

- @codemirror/commands 6.11.2 (MIT)
- @codemirror/lang-markdown 6.5.3 (MIT)
- @codemirror/language 6.13.1 (MIT)
- @codemirror/merge 6.13.0 (MIT)
- @codemirror/search 6.7.3 (MIT)
- @codemirror/state 6.7.6 (MIT)
- @codemirror/streamparser 6.0.0 (MIT)
- @codemirror/view 6.44.5 (MIT)
- @lezer/common 1.5.7 (MIT)
- @lezer/highlight 1.2.5 (MIT)
- @lezer/markdown 1.8.3 (MIT)
- @marijn/find-cluster-break 1.0.4 (MIT)
- @replit/codemirror-vim 6.4.0 (MIT)
- @replit/codemirror-vim-core 0.1.0 (MIT)
- style-mod 4.1.5 (MIT)
- w3c-keyname 2.2.8 (MIT)

## SHA-256

Packages:

```text
a246b080ef20370b5700c0c6aa49290c31b16ac71fe4a5d4eac84db691d363a0  dompurify-3.5.2.tgz
8e4c711599f5dc4fb4000ab3c3d4fe5ae6d5057405c7e8f99eea7850fa8c3f8c  highlightjs-cdn-assets-11.13.0.tgz
a270b642cdaa61db7b8b52f9aa8aa910367116a337dd31a0fb36da4df2513ecf  katex-0.19.3.tgz
0ee1e78ae8fd942ead73da8c17f47f56adc7380ded879debe22c6723a2468598  markdown-it-15.2.1.tgz
522381c29319c8c9af88f364a33f54e677e6ba5f5a4605e03e30488dad2a2296  markdown-it-footnote-4.1.0.tgz
afca1f328047ecd9a121ed3148232b91166c374766011c8f85372a7a0d18c2b3  markdown-it-texmath-1.0.0.tgz
b53f1c4cf2da9c6c17fc1f09c47e5468a53df95b946bf971de53fcd675e0400f  mermaid-13.0.0.tgz
```

Files, for `shasum -a 256 -c` in this directory:

```text
77c300b8a50b05fc57eff8564ef879e067d5b58f14015202ce945828b6373cf1  vendor/markdown-it.min.js
d8b24d97a40828d22fe71ffe5eab0b27013cbb10cf447ba79e89c7ba581c97b6  vendor/markdown-it-footnote.min.js
926e075a1745e1019813b8418b90183feea0c7b3782c85dceb4f246da999edc6  vendor/texmath.js
06304a5de1d3fa5b5d4029e6036b083d061e9f023f27e1ee9cc03a504fa92aba  vendor/highlight.min.js
6b13bcb34954fac7b2af5ffbe412185c55df54e651eaab2d47a5f9e79e5fa42a  vendor/purify.min.js
77f0f3640297ee2311544427574bb0566b641b75a32fd5efc5aff8727cb3d73a  vendor/katex.min.js
c2f5424763415406db8d7fbfd161ef2b5bd5dccd57903b8e49cae35cf22a892b  vendor/katex.min.css
bf855332d909c8a5ec994c173e012110dea009ff1fc5d562cd736a76d4971bc5  vendor/mermaid.min.js
5bf3fec9974d2b8cbc72c5d4abc68a136461791f6da1b3a88c481a2de2324c6b  vendor/codemirror.min.js
0cdd387c9590a1a9f9794560022dbb59654a7d86f187aa0c81495ad42d3a7308  vendor/fonts/KaTeX_AMS-Regular.woff2
de7701e42cf1f4cf0b766c03fb27977207eee2f4fd5d76fa82188406da43ea4c  vendor/fonts/KaTeX_Caligraphic-Bold.woff2
5d53e70ad607c2352162dec9e0923fb54ecdafaccbf604cd8dcf7d00facb989b  vendor/fonts/KaTeX_Caligraphic-Regular.woff2
74444efd593c005e3f4573b44524704c0af0a937fe911cca9e94068d0d140d3f  vendor/fonts/KaTeX_Fraktur-Bold.woff2
51814d270d06ff0255dba0799994fa4d8c84d11f09951d47595f4abb1f3602dc  vendor/fonts/KaTeX_Fraktur-Regular.woff2
0f60d1b897938ec918c8ce073092411baf9438f6739465693ff18b0f9d20b021  vendor/fonts/KaTeX_Main-Bold.woff2
99cd42a3c072d918f2f44984a807cf7aa16e13545fd0875fc07c6c65f99e715b  vendor/fonts/KaTeX_Main-BoldItalic.woff2
97479ca6cce906abc961ecac96faa5f9ca2e61b8e7670d475826bcdee9a7c267  vendor/fonts/KaTeX_Main-Italic.woff2
c2342cd8b869e01752a9321dc17213fc40d4d04c79688c1d43f2cf316abd7866  vendor/fonts/KaTeX_Main-Regular.woff2
dc47344dbb6cb5b655c8460d561f4df5f501b90c804ad3c6cec65fe322351ab1  vendor/fonts/KaTeX_Math-BoldItalic.woff2
7af58c5ec8f132a2ddde9027c6d7814decce4d3b822a11192a42a20e2e973264  vendor/fonts/KaTeX_Math-Italic.woff2
e99ae51144bf1232efcc1bfe5add36262c6866b0faab24fa75740e1b98577a62  vendor/fonts/KaTeX_SansSerif-Bold.woff2
00b26ac825e2095056396e0553b8ac26d3f8ad158c3826e28b4c45b385c4714a  vendor/fonts/KaTeX_SansSerif-Italic.woff2
68e8c73ef42afd3ccec58bf0fba302cce448938e7fc020a5e31f8a952eee1342  vendor/fonts/KaTeX_SansSerif-Regular.woff2
036d4e95149b69ff9bcc0cd55771efeb25ffa3947293e69acd78d5ac328c684b  vendor/fonts/KaTeX_Script-Regular.woff2
6b47c40166b6dbe21a5dfca7718413f2147fd2399be1ba605d8ad39cedf25dfe  vendor/fonts/KaTeX_Size1-Regular.woff2
d04c54219f9eaec6d4d4fd42dfb28785975a4794d6b2fc71e566b9cd6db842dd  vendor/fonts/KaTeX_Size2-Regular.woff2
73d591271b1604960cb10bb90fee021670af7297017e0e98480b332d11f51995  vendor/fonts/KaTeX_Size3-Regular.woff2
a4af7d414440a1c1790825cfb700cf9cf43b0f2c4b04f0ebc523011ad9853ec0  vendor/fonts/KaTeX_Size4-Regular.woff2
71d517d67827787cfabdf186914cc3358eda539e37931941f2b2fd4a21f68c0b  vendor/fonts/KaTeX_Typewriter-Regular.woff2
```

## Updating

Replace the files, their licenses and the lines above together, then run `DocumentWindowTests` and `DocumentEditingTests`. They open hostile documents in a real web view and check that nothing runs and nothing is loaded. An update of DOMPurify or Mermaid must never skip them.
