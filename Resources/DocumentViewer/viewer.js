// Runs in a world of its own: the page may run no script at all, and what the
// document holds never gets here as anything but text.
globalThis.nekox = (() => {
  'use strict';

  const escape = (text) => text.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
  const post = (message) => webkit.messageHandlers.nekox.postMessage(message);
  const page = document.getElementById('nekox-page');
  const PREFIX = 'user-content-';
  const LINE = 'data-nekox-line';
  const FROM = 'data-nekox-from';

  // MARK: Markdown

  // KaTeX is large, so formulas are only marked here and set once it is loaded.
  const marker = {
    renderToString: (tex, { displayMode }) =>
      `<code class="math${displayMode ? ' display' : ''}">${escape(tex).replace(/\$/g, '&#36;')}</code>`,
  };
  const md = markdownit({ html: true, linkify: true })
    .use(markdownitFootnote)
    .use(texmath, { engine: marker, delimiters: ['dollars', 'brackets'] });
  // "README.md" is a file, not a site in Moldova.
  md.linkify.set({ fuzzyLink: false });

  md.core.ruler.push('nekox', (state) => {
    const slugs = new Map();
    state.tokens.forEach((token, i) => {
      // Where the block is in the source, for the editor beside it.
      if (token.level === 0 && token.map && token.nesting >= 0) token.attrSet(LINE, String(token.map[0]));
      // The same for what is inside, for the notes. The text of a fence begins below it.
      if (token.map && token.nesting >= 0) token.attrSet(FROM, String(token.map[0] + (token.type === 'fence' ? 1 : 0)));
      if (token.type === 'heading_open') {
        const text = state.tokens[i + 1].children.map((t) => (t.type === 'text' || t.type === 'code_inline' ? t.content : '')).join('');
        const slug = text.trim().toLowerCase().replace(/[^\p{L}\p{N}\p{M}\s_-]/gu, '').replace(/\s/g, '-');
        const count = slugs.get(slug) ?? 0;
        slugs.set(slug, count + 1);
        token.attrSet('id', count ? `${slug}-${count}` : slug);
      } else if (token.type === 'th_open' || token.type === 'td_open') {
        // Styles do not pass the sanitizer.
        const align = /text-align:(\w+)/.exec(token.attrGet('style') ?? '');
        if (align) token.attrs = [['align', align[1]]];
      }
    });
  });

  const clean = {
    RETURN_DOM_FRAGMENT: true,
    USE_PROFILES: { html: true },
    FORBID_TAGS: ['style', 'form', 'input', 'button', 'textarea', 'select', 'dialog', 'audio', 'video', 'picture', 'source', 'map'],
    FORBID_ATTR: ['style', 'srcset', 'background', 'usemap', 'popover', 'popovertarget'],
    ALLOW_DATA_ATTR: false,
    ADD_ATTR: [LINE, FROM],
    SANITIZE_NAMED_PROPS: true,
  };

  function parse(text) {
    text = text.replace(/^\uFEFF/, '');
    const count = text.split('\n').length;
    // A document can use the names as well, with anything in them.
    const lineIn = (value) => {
      const line = /^\d{1,9}$/.test(value) ? above + Number(value) : NaN;
      return line < count ? line : null;
    };
    const front = /^---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/.exec(text);
    const html = front ? `<pre class="front"><code class="language-yaml">${escape(front[1])}</code></pre>` : '';
    const fragment = DOMPurify.sanitize(html + md.render(front ? text.slice(front[0].length) : text), clean);
    const above = front ? front[0].split('\n').length - 1 : 0;
    let line = 0;
    return [...fragment.childNodes].filter((n) => n.nodeType === 1 || n.textContent.trim()).map((node) => {
      each(node, `[${LINE}]`, (marked) => {
        const own = lineIn(marked.getAttribute(LINE));
        // The lines only go up.
        if (own !== null && own > line) line = own;
        marked.removeAttribute(LINE);
      });
      const marks = [];
      each(node, `[${FROM}]`, (marked) => {
        const own = lineIn(marked.getAttribute(FROM));
        if (own !== null) marks.push({ element: marked, line: own });
        marked.removeAttribute(FROM);
      });
      return { node, line, marks };
    });
  }

  // MARK: What Markdown itself leaves plain

  const each = (root, selector, body) => {
    if (root.nodeType !== 1) return;
    if (root.matches(selector)) body(root);
    root.querySelectorAll(selector).forEach(body);
  };
  const make = (tag, className, text) => {
    const element = document.createElement(tag);
    element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  };

  /// The text of each diagram. A document can use the class names of the viewer, but it cannot get in here.
  const sources = new WeakMap();
  /// What stands for a picture until it is loaded.
  const pictures = new WeakMap();
  /// The source of each formula that is set.
  const formulas = new WeakMap();
  const diagrams = (root) => [...root.querySelectorAll('.mermaid-source')].filter((e) => sources.has(e));

  /// `holder` is a detached parent, so that a block can be replaced or wrapped.
  function decorate(holder) {
    // A formula is replaced later. The block it stands in has to stay.
    const setApart = (block, code) => {
      const section = make('section', '');
      block.replaceWith(section);
      section.append(code);
    };
    [...holder.children].filter((e) => e.matches('code.math')).forEach((code) => setApart(code, code));
    each(holder, 'table', (table) => {
      const wrap = make('div', 'wide');
      table.replaceWith(wrap);
      wrap.append(table);
    });
    each(holder, 'li', (item) => {
      const first = item.firstElementChild?.tagName === 'P' ? item.firstElementChild.firstChild : item.firstChild;
      const box = first?.nodeType === 3 && /^\s*\[([ xX])\]\s+/.exec(first.data);
      if (!box) return;
      first.data = first.data.slice(box[0].length);
      first.before(make('span', box[1] === ' ' ? 'box' : 'box done'));
      item.classList.add('task');
    });
    each(holder, 'blockquote', (quote) => {
      const first = quote.firstElementChild?.firstChild;
      const kind = first?.nodeType === 3 && /^\[!(note|tip|important|warning|caution)\]\s*$/i.exec(first.data.split('\n')[0]);
      if (!kind) return;
      const name = kind[1].toLowerCase();
      first.data = first.data.slice(first.data.split('\n')[0].length);
      if (first.nextSibling?.nodeName === 'BR') first.nextSibling.remove();
      quote.classList.add('alert', `alert-${name}`);
      quote.prepend(make('p', 'alert-title', name[0].toUpperCase() + name.slice(1)));
    });
    each(holder, 'img', (img) => {
      const source = img.getAttribute('src') ?? '';
      if (/^data:image\//i.test(source)) return;
      const isLocal = /^(?![a-z][a-z0-9+.-]*:|[/#?]).*\.(png|jpe?g|gif|webp|svg)(?:[?#].*)?$/i.test(source);
      const label = make(/^https?:/i.test(source) ? 'a' : 'span', 'picture', `🖼 ${img.alt || source}`);
      label.title = source;
      if (label.tagName === 'A') label.href = source;
      if (img.closest('a')) label.removeAttribute('href');
      if (isLocal) {
        img.removeAttribute('src');
        pictures.set(label, { source, img });
      }
      img.replaceWith(label);
    });
    each(holder, 'pre > code', (code) => {
      const language = /(?:^|\s)language-(\S+)/.exec(code.className)?.[1].toLowerCase();
      const block = code.parentElement;
      if (language === 'mermaid') {
        const wrap = make('div', 'wide mermaid-source');
        block.replaceWith(wrap);
        wrap.append(block);
        sources.set(wrap, code.textContent);
      } else if (language === 'math') {
        setApart(block, make('code', 'math display', code.textContent));
      } else if (language && hljs.getLanguage(language) && code.textContent.length < 200_000) {
        code.innerHTML = hljs.highlight(code.textContent, { language, ignoreIllegals: true }).value;
      }
    });
  }

  function typeset(root) {
    root.querySelectorAll('code.math').forEach((code) => {
      const displayMode = code.classList.contains('display');
      const out = make('span', displayMode ? 'math-block' : 'math-inline');
      // KaTeX shows what it cannot read in red. `trust` stays off, so no links or styles from the document.
      katex.render(code.textContent, out, { displayMode, throwOnError: false, maxSize: 40, maxExpand: 1000 });
      formulas.set(out, code.textContent);
      code.replaceWith(out);
    });
  }

  /// What stands in the text for something that is drawn, the same before and after. Null for all else.
  function sourceOf(element) {
    const picture = pictures.get(element) ?? loaded.get(element);
    if (picture) return `![${picture.img.alt}](${picture.source})`;
    return sources.get(element) ?? formulas.get(element) ?? (element.matches('code.math') ? element.textContent : null);
  }

  /// One after the other. The app gets them from the host of the document, if the document there shows them.
  let pictureCount = 0;
  async function loadPictures(doc) {
    for (const label of doc.root.querySelectorAll('.picture')) {
      const picture = pictures.get(label);
      if (!picture || picture.isTried) continue;
      picture.isTried = true;
      const address = `nekox-doc://picture/${encodeURIComponent(doc.id)}/${++pictureCount}?src=${encodeURIComponent(picture.source)}`;
      const img = picture.img.cloneNode();
      img.classList.add('local-picture');
      img.src = address;
      try { await img.decode(); } catch { continue; }
      if (!label.isConnected && doc === current) continue;
      loaded.set(img, picture);
      if (doc === current) keepingPlace(() => label.replaceWith(img));
      else label.replaceWith(img);
      onDraw?.(doc);
    }
  }
  const loaded = new WeakMap();
  /// `again` also gets those that are there already, which can have changed.
  function retryPictures(again) {
    const doc = current;
    if (!doc) return;
    doc.root.querySelectorAll('.picture').forEach((label) => { if (pictures.has(label)) pictures.get(label).isTried = false; });
    if (again) {
      doc.root.querySelectorAll('.local-picture').forEach(async (img) => {
        const picture = loaded.get(img);
        if (!picture) return;
        const fresh = img.cloneNode();
        fresh.src = `nekox-doc://picture/${encodeURIComponent(doc.id)}/${++pictureCount}?src=${encodeURIComponent(picture.source)}`;
        try { await fresh.decode(); } catch { return; }
        loaded.set(fresh, picture);
        if (doc === current) keepingPlace(() => img.replaceWith(fresh));
        else img.replaceWith(fresh);
        onDraw?.(doc);
      });
    }
    loadPictures(doc);
  }

  let diagramCount = 0;
  let themeCount = 0;
  async function draw(doc, again = false) {
    const put = (wrap, ...nodes) => {
      if (doc === current) keepingPlace(() => wrap.replaceChildren(...nodes));
      else wrap.replaceChildren(...nodes);
      onDraw?.(doc);
    };
    for (const wrap of diagrams(doc.root)) {
      if (!again && wrap.dataset.drawn) continue;
      wrap.dataset.drawn = '1';
      const count = themeCount;
      const source = sources.get(wrap);
      try {
        const { svg } = await mermaid.render(`nekox-diagram-${++diagramCount}`, source);
        // Whoever changed the theme draws all of them again.
        if (count !== themeCount) continue;
        const drawn = DOMPurify.sanitize(svg, {
          RETURN_DOM_FRAGMENT: true,
          USE_PROFILES: { svg: true, svgFilters: true },
          ADD_TAGS: ['style'],
          FORBID_TAGS: ['a', 'image', 'use', 'feImage'],
        });
        const figure = make('div', 'diagram');
        figure.append(drawn);
        put(wrap, figure);
      } catch (error) {
        if (count !== themeCount) continue;
        const block = make('pre', 'failed');
        block.append(make('code', '', source));
        put(wrap, block, make('div', 'problem', String(error?.message ?? error)));
      }
    }
  }

  // MARK: Documents

  const docs = new Map();
  let current = null;
  let theme = {};
  const scroller = document.scrollingElement;
  const needs = (root) => [
    ...(!globalThis.katex && root.querySelector('code.math') ? ['katex'] : []),
    ...(!globalThis.mermaid && diagrams(root).length ? ['mermaid'] : []),
  ];

  /// Keeps in place whatever is at the top of the window, whatever `change` does above it.
  function keepingPlace(change) {
    const blocks = current ? [...current.root.children] : [];
    const seen = blocks.findIndex((b) => b.getBoundingClientRect().bottom > 0);
    const before = blocks.slice(Math.max(seen, 0)).map((block) => [block, block.getBoundingClientRect().top]);
    const y = scroller.scrollTop;
    change();
    if (y <= 0) return;
    const anchor = before.find(([block]) => block.isConnected);
    scroller.scrollTop = anchor ? y + anchor[0].getBoundingClientRect().top + (scroller.scrollTop - y) - anchor[1] : y;
  }

  /// For each new block the old one that it is, or null: the longest common subsequence.
  function common(old, fresh) {
    const result = fresh.map(() => null);
    const width = fresh.length + 1;
    if (!old.length || !fresh.length || old.length * fresh.length > 4_000_000) return result;
    const lengths = new Uint16Array((old.length + 1) * width);
    for (let i = old.length - 1; i >= 0; i--) {
      for (let j = fresh.length - 1; j >= 0; j--) {
        const at = i * width + j;
        lengths[at] = old[i].key === fresh[j].key ? lengths[at + width + 1] + 1 : Math.max(lengths[at + width], lengths[at + 1]);
      }
    }
    for (let i = 0, j = 0; i < old.length && j < fresh.length;) {
      const at = i * width + j;
      if (old[i].key === fresh[j].key) result[j++] = old[i++];
      else if (lengths[at + width] >= lengths[at + 1]) i++;
      else j++;
    }
    return result;
  }

  /// Only the blocks that differ are replaced. The others keep their diagrams.
  function fill(doc, text) {
    const fresh = parse(text).map(({ node, line, marks }) => ({ key: node.nodeType === 1 ? node.outerHTML : node.textContent, node, line, marks }));
    const old = doc.blocks;
    let start = 0;
    while (start < old.length && start < fresh.length && old[start].key === fresh[start].key) start++;
    let end = 0;
    while (end < old.length - start && end < fresh.length - start && old[old.length - 1 - end].key === fresh[fresh.length - 1 - end].key) end++;
    const kept = common(old.slice(start, old.length - end), fresh.slice(start, fresh.length - end));
    const stays = new Set(kept);
    old.slice(start, old.length - end).filter((b) => !stays.has(b)).forEach((block) => block.nodes.forEach((node) => node.remove()));
    let next = old[old.length - end]?.nodes[0] ?? null;
    const middle = [];
    for (let i = kept.length - 1; i >= 0; i--) {
      let block = kept[i];
      if (!block) {
        const { key, node } = fresh[start + i];
        const holder = document.createElement('div');
        holder.append(node);
        decorate(holder);
        block = { key, nodes: [...holder.childNodes] };
        block.nodes.forEach((node) => doc.root.insertBefore(node, next));
      }
      next = block.nodes[0] ?? next;
      middle.unshift(block);
    }
    doc.blocks = [...old.slice(0, start), ...middle, ...old.slice(old.length - end)];
    doc.blocks.forEach((block, i) => {
      block.line = fresh[i].line;
      // The same block can be on other lines now, but its elements are the old ones.
      const { marks } = fresh[i];
      block.marks = block.marks?.length === marks.length ? marks.map(({ line }, k) => ({ element: block.marks[k].element, line })) : marks;
    });
    doc.lines = text.split('\n').length;
  }

  /// Sets what is still plain, as far as the libraries for it are loaded.
  async function enhance() {
    const doc = current;
    if (!doc) return [];
    if (globalThis.katex) {
      keepingPlace(() => typeset(doc.root));
      onDraw?.(doc);
    }
    loadPictures(doc);
    if (globalThis.mermaid) await draw(doc);
    if (find.query && doc === current) search(find.query, false);
    return needs(doc.root);
  }

  function show(id, text) {
    let doc = docs.get(id);
    if (current && current !== doc) current.y = scroller.scrollTop;
    if (!doc) {
      doc = { id, root: document.createElement('article'), blocks: [], lines: 0, y: 0, text: null };
      docs.set(id, doc);
    }
    const isNew = current !== doc;
    if (isNew) {
      page.replaceChildren(doc.root);
      current = doc;
    }
    if (text !== null && text !== doc.text) {
      if (isNew) fill(doc, text);
      else keepingPlace(() => fill(doc, text));
      doc.text = text;
    }
    if (text !== null) onFill?.(doc);
    if (isNew) scroller.scrollTop = doc.y;
    if (isNew) {
      onShow?.(id);
      nekox.notes?.paint();
    }
    if (find.query) search(find.query, false);
    return enhance();
  }

  /// Another text for a document that is not in front. It is there for the notes on it, and drawn once it is shown.
  function update(id, text) {
    const doc = docs.get(id);
    if (!doc || doc === current) return false;
    if (text !== doc.text) {
      fill(doc, text);
      doc.text = text;
      onFill?.(doc);
    }
    return true;
  }

  /// Until the document with this id is there, no other is, neither to see nor to write in.
  function hideAllBut(id) {
    if (!current || current.id === id) return;
    current.y = scroller.scrollTop;
    current = null;
    page.replaceChildren();
    onShow?.(null);
    nekox.notes?.paint();
  }

  /// Called with each document that comes to the front.
  let onShow = null;
  /// Called with a document that has another text, and with one where something was drawn.
  let onFill = null;
  let onDraw = null;

  // MARK: Lines of the source

  const margin = 18;
  /// Where each block begins and ends, on the page and in the source.
  function places() {
    const blocks = (current?.blocks ?? []).map((b) => ({ line: b.line, element: b.nodes.find((n) => n.nodeType === 1 && n.isConnected) })).filter((b) => b.element);
    return blocks.map((b, i) => {
      const box = b.element.getBoundingClientRect();
      return { line: b.line, end: Math.max(blocks[i + 1]?.line ?? current.lines, b.line), top: box.top, bottom: Math.max(blocks[i + 1]?.element.getBoundingClientRect().top ?? box.bottom, box.top + 1) };
    });
  }
  /// The line at the top of the window, from 0 and with a fraction.
  function lineAtTop() {
    // Positions are not whole numbers, and a block that ends here does not count.
    const place = places().find((p) => p.bottom > margin + 2);
    if (!place) return 0;
    return place.line + Math.min(Math.max((margin - place.top) / (place.bottom - place.top), 0), 1) * (place.end - place.line);
  }
  function scrollToLine(line) {
    const place = places().findLast((p) => p.line <= line);
    if (!place) return;
    const share = place.end > place.line ? Math.min((line - place.line) / (place.end - place.line), 1) : 0;
    const top = line <= 0 ? 0 : scroller.scrollTop + place.top + share * (place.bottom - place.top) - margin;
    scroller.scrollTo({ top, behavior: 'instant' });
  }

  function close(id) {
    nekox.notes?.drop(id);
    if (docs.get(id) === current) {
      page.replaceChildren();
      current = null;
    }
    docs.delete(id);
  }

  async function setTheme(values) {
    theme = values;
    for (const [name, value] of Object.entries(values)) document.documentElement.style.setProperty(`--${name}`, value);
    if (globalThis.mermaid) {
      themeCount++;
      setUpMermaid();
      for (const doc of docs.values()) await draw(doc, true);
    }
  }

  function setUpMermaid() {
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: 'base',
      themeVariables: {
        darkMode: theme.scheme === 'dark',
        background: theme.bg,
        mainBkg: theme.elevated,
        primaryColor: theme.elevated,
        primaryTextColor: theme.text,
        primaryBorderColor: theme.muted,
        secondaryColor: theme.elevated,
        tertiaryColor: theme.elevated,
        lineColor: theme.secondary,
        textColor: theme.text,
        noteBkgColor: theme.elevated,
        noteTextColor: theme.text,
        noteBorderColor: theme.waiting,
        clusterBkg: theme.bg,
        clusterBorder: theme.border,
        edgeLabelBackground: theme.bg,
        fontSize: '14px',
      },
    });
  }

  // MARK: Moving

  const line = 58;
  const smooth = (top, isRepeat) => scroller.scrollBy({ top, behavior: isRepeat ? 'instant' : 'smooth' });
  function heading(direction) {
    const tops = [...(current?.root.querySelectorAll('h1,h2,h3,h4,h5,h6') ?? [])].map((h) => h.getBoundingClientRect().top - 18);
    const top = direction > 0 ? tops.find((t) => t > 4) : tops.findLast((t) => t < -4);
    if (top !== undefined) smooth(top);
  }
  const moves = {
    down: (r) => smooth(line, r),
    up: (r) => smooth(-line, r),
    halfDown: (r) => smooth(innerHeight / 2, r),
    halfUp: (r) => smooth(-innerHeight / 2, r),
    pageDown: (r) => smooth(innerHeight - line, r),
    pageUp: (r) => smooth(line - innerHeight, r),
    top: () => scroller.scrollTo({ top: 0, behavior: 'instant' }),
    bottom: () => {
      // The page goes on below the text, so that the end of it can be read at eye level.
      const last = current?.root.lastElementChild?.getBoundingClientRect().bottom ?? 0;
      scroller.scrollTo({ top: Math.max(0, scroller.scrollTop + last - innerHeight + 40), behavior: 'instant' });
    },
    nextHeading: () => heading(1),
    previousHeading: () => heading(-1),
  };
  const move = (name, isRepeat) => moves[name]?.(isRepeat);

  // MARK: Find

  const find = { query: '', ranges: [], index: -1 };
  const paint = () => {
    const range = find.ranges[find.index];
    // Highlights do not show on the text of a diagram.
    page.querySelectorAll('.diagram .found').forEach((e) => e.classList.remove('found', 'current'));
    for (const each of find.ranges) {
      const owner = each.startContainer.parentElement;
      if (owner.closest('.diagram')) owner.classList.add('found', ...(each === range ? ['current'] : []));
    }
    if (CSS.highlights) {
      CSS.highlights.set('nekox-find', new Highlight(...find.ranges));
      if (range) CSS.highlights.set('nekox-find-current', Object.assign(new Highlight(range), { priority: 1 }));
      else CSS.highlights.delete('nekox-find-current');
    } else if (range) {
      const selection = getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
    }
  };
  const result = () => ({ index: find.index, count: find.ranges.length });

  function search(query, moves = true) {
    find.query = query;
    find.ranges = [];
    const place = find.index;
    find.index = -1;
    if (query && current) {
      // One text for the document, so that a match can go across bold or code.
      const parts = [];
      let text = '';
      let block = null;
      const walker = document.createTreeWalker(current.root, NodeFilter.SHOW_TEXT, (node) =>
        node.parentElement.closest('.katex-mathml, style') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
      while (walker.nextNode()) {
        const node = walker.currentNode;
        const owner = node.parentElement.closest('p,li,h1,h2,h3,h4,h5,h6,td,th,pre,text,summary,div');
        if (owner !== block) text += '\n';
        block = owner;
        parts.push({ node, start: text.length });
        text += node.data;
      }
      // As in Vim with smartcase.
      const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), query === query.toLowerCase() ? 'giu' : 'gu');
      const at = (offset) => {
        let low = 0;
        let high = parts.length - 1;
        while (low < high) {
          const middle = (low + high + 1) >> 1;
          if (parts[middle].start <= offset) low = middle;
          else high = middle - 1;
        }
        return [parts[low].node, Math.min(offset - parts[low].start, parts[low].node.length)];
      };
      for (const match of text.matchAll(pattern)) {
        const range = document.createRange();
        range.setStart(...at(match.index));
        const [node, offset] = at(match.index + match[0].length - 1);
        range.setEnd(node, Math.min(offset + 1, node.length));
        find.ranges.push(range);
        if (find.ranges.length >= 5000) break;
      }
      if (find.ranges.length) {
        // What is folded away has no height.
        const below = find.ranges.findIndex((r) => {
          const box = r.getBoundingClientRect();
          return box.height > 0 && box.top >= 0;
        });
        find.index = moves ? Math.max(below, 0) : Math.min(Math.max(place, 0), find.ranges.length - 1);
      }
    }
    paint();
    if (moves) reveal();
    return result();
  }

  function unfold(element) {
    for (let d = element.closest('details:not([open])'); d; d = d.parentElement.closest('details:not([open])')) d.open = true;
  }

  function reveal() {
    const range = find.ranges[find.index];
    if (range) bring(range);
  }

  /// Into sight, if it is not.
  function bring(range) {
    unfold(range.startContainer.parentElement);
    const box = range.getBoundingClientRect();
    if (box.top < 60 || (box.bottom > innerHeight - 60 && box.top > innerHeight * 0.4)) scroller.scrollBy({ top: box.top - innerHeight * 0.35, behavior: 'instant' });
    const wide = range.startContainer.parentElement.closest('.wide, pre');
    const frame = wide?.getBoundingClientRect();
    if (frame && (box.left < frame.left || box.right > frame.right)) wide.scrollLeft += box.left - frame.left - frame.width / 3;
  }

  function step(offset) {
    if (find.ranges.length) {
      find.index = (find.index + offset + find.ranges.length) % find.ranges.length;
      paint();
      reveal();
    }
    return result();
  }

  // MARK: Links

  function jump(name) {
    const id = PREFIX + name;
    const target = document.getElementById(id) ?? document.getElementById(id.toLowerCase());
    if (!target) return false;
    unfold(target);
    scroller.scrollBy({ top: target.getBoundingClientRect().top - 18, behavior: 'instant' });
    return true;
  }
  document.addEventListener('click', (event) => {
    const link = event.target.closest?.('a[href]');
    if (!link) return;
    event.preventDefault();
    const href = link.getAttribute('href');
    if (!href.startsWith('#')) return post({ link: href });
    let name = href.slice(1);
    try { name = decodeURIComponent(name); } catch { /* as it is */ }
    jump(name);
  }, true);
  document.addEventListener('auxclick', (event) => event.preventDefault(), true);
  document.addEventListener('dragstart', (event) => {
    if (event.target.closest?.('a, img')) event.preventDefault();
  }, true);

  // MARK: Width

  // The list of notes beside the page comes and goes, and the text must not run away from the reader.
  let top = null;
  let topTimer = null;
  const noteTop = () => {
    const element = document.elementFromPoint(innerWidth / 2, 24)?.closest('article *');
    top = element && scroller.scrollTop > 0 ? { element, y: element.getBoundingClientRect().top } : null;
  };
  addEventListener('scroll', () => {
    clearTimeout(topTimer);
    topTimer = setTimeout(noteTop, 80);
  }, { passive: true });
  let lastWidth = innerWidth;
  addEventListener('resize', () => {
    if (innerWidth === lastWidth) return;
    lastWidth = innerWidth;
    if (top?.element.isConnected) scroller.scrollBy({ top: top.element.getBoundingClientRect().top - top.y, behavior: 'instant' });
  });

  return {
    show, update, hideAllBut, close, enhance, setTheme, move, search, step, jump, retryPictures,
    // For editor.js.
    inside: { post, docs, lineAtTop, scrollToLine, get current() { return current; }, set onShow(body) { onShow = body; } },
    // For notes.js.
    text: { sourceOf, bring, set onFill(body) { onFill = body; }, set onDraw(body) { onDraw = body; } },
    loaded: () => { if (globalThis.mermaid) setUpMermaid(); },
    // For the tests.
    state: () => ({ y: scroller.scrollTop, height: scroller.scrollHeight, text: current?.root.innerText ?? '' }),
  };
})();
