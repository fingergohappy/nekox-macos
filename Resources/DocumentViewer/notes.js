// Notes on the document that is shown. The app keeps them. This finds their places, colours them, and has the field to write
// one. After align.js and viewer.js, in the same world. Nothing in the document itself changes for a note.
nekox.notes = (() => {
  'use strict';

  const { read, versionOf, capture, follow, unitAt, strip } = nekoxAlign;
  const { inside: { post, docs }, text: page } = nekox;
  const scroller = document.scrollingElement;
  const BLOCK = 'p,li,h1,h2,h3,h4,h5,h6,tr,pre,dt,dd,summary,figcaption,blockquote,div,section,article';
  /// By document: the notes as the app has them, and where they are.
  const all = new Map();
  let current = null;
  /// The note that is being written.
  let writing = null;
  let clicked = null;

  /// Only this document, not the one that happens to be in front.
  const isEditing = (doc) => nekox.editor?.isOpen(doc.id) === true;
  /// The first in a sorted list that is not less than `value`.
  function firstFrom(sorted, value) {
    let low = 0, high = sorted.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (sorted[middle] < value) low = middle + 1;
      else high = middle;
    }
    return low;
  }

  // MARK: Text of the page

  /// The text of the document with the nodes it comes from. Formulas, diagrams and pictures are there with their source, so
  /// that it does not matter whether they are drawn yet.
  function modelOf(doc) {
    if (doc.model) return doc.model;
    const parts = [], units = [], owners = new Map(), byNode = new Map();
    let raw = '', owner = null, cell = null, from = 0;
    const end = () => {
      if (raw.length === from) return;
      if (owner?.tagName !== 'PRE') units.push({ from, to: raw.length, owner });
      else {
        for (let start = from; start <= raw.length;) {
          const next = raw.indexOf('\n', start);
          const stop = next < 0 ? raw.length : next;
          units.push({ from: start, to: stop, owner });
          start = stop + 1;
        }
      }
      raw += '\n';
      from = raw.length;
    };
    const add = (node, text, parent) => {
      let own = owners.get(parent);
      if (!own) owners.set(parent, own = { block: parent.closest(BLOCK), cell: parent.closest('td,th') });
      // A diagram is a block of its own.
      if (node.nodeType === 1 && node.classList.contains('mermaid-source')) own = { block: node, cell: null };
      if (own.block !== owner) { end(); owner = own.block; cell = own.cell; }
      if (own.cell !== cell) { raw += '  '; cell = own.cell; }
      byNode.set(node, parts.length);
      parts.push({ node, start: raw.length, end: raw.length + text.length });
      raw += text;
    };
    const walk = (parent) => {
      for (let node = parent.firstChild; node; node = node.nextSibling) {
        if (node.nodeType === 3) { if (node.data) add(node, node.data, parent); continue; }
        if (node.nodeType !== 1) continue;
        const source = page.sourceOf(node);
        if (source === null) walk(node);
        else if (source) add(node, source, parent);
      }
    };
    walk(doc.root);
    end();
    return doc.model = Object.assign(read(raw, units), { parts, byNode });
  }

  const partAt = (model, offset) => {
    let low = 0, high = model.parts.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (model.parts[middle].start <= offset) low = middle;
      else high = middle - 1;
    }
    return low;
  };

  function rangeOf(model, { from, to }) {
    const range = document.createRange();
    const [first, last] = [model.at[from], model.at[to - 1]];
    const a = model.parts[partAt(model, first)], b = model.parts[partAt(model, last)];
    if (a.node.nodeType === 3) range.setStart(a.node, Math.min(first - a.start, a.node.length));
    else range.setStartBefore(a.node);
    if (b.node.nodeType === 3) range.setEnd(b.node, Math.min(last - b.start + 1, b.node.length));
    else range.setEndAfter(b.node);
    return range;
  }

  /// Between two characters of the text without white space.
  const placeOf = (model, offset) => firstFrom(model.at, offset);

  /// `isEnd`: what is drawn counts as a whole.
  function offsetOf(model, range, isEnd) {
    const [container, offset] = isEnd ? [range.endContainer, range.endOffset] : [range.startContainer, range.startOffset];
    for (let node = container; node && node.nodeName !== 'ARTICLE'; node = node.parentNode) {
      const part = model.parts[model.byNode.get(node)];
      if (part) return node === container && node.nodeType === 3 ? part.start + offset : isEnd ? part.end : part.start;
    }
    // The parts are in order, so half of them can be left out each time.
    let low = 0, high = model.parts.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      const side = range.comparePoint(model.parts[middle].node, 0);
      if (side < 0 || (isEnd && side === 0)) low = middle + 1;
      else high = middle;
    }
    if (isEnd) return low ? model.parts[low - 1].end : 0;
    return low < model.parts.length ? model.parts[low].start : model.raw.length;
  }

  // MARK: Lines

  /// Without what Markdown and the page do not have in common. A link is there with and without its address.
  const plain = (text) => text.replace(/[*_`~\\|\s]/g, '');
  const plainLine = (line) => {
    const text = plain(line);
    return line.includes('](') ? `${text}\n${plain(line.replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1'))}` : text;
  };

  /// The only line with this text, or null. Looked up in pieces of the source, not in each line.
  const PIECE = 8;
  function onlyLine(doc, text) {
    if (text.length < 2 * PIECE - 1) return null;
    const { source } = doc;
    if (!source.pieces) {
      source.pieces = new Map();
      source.starts = [];
      source.all = source.lines.join('\n');
      let start = 0;
      for (const line of source.lines) { source.starts.push(start); start += line.length + 1; }
      for (let i = 0; i + PIECE <= source.all.length; i += PIECE) {
        const piece = source.all.slice(i, i + PIECE), found = source.pieces.get(piece);
        if (found) found.push(i);
        else source.pieces.set(piece, [i]);
      }
    }
    let only = null;
    // Wherever the text is, one of the pieces begins in its first few letters.
    for (let i = 0; i < PIECE; i++) {
      const places = source.pieces.get(text.slice(i, i + PIECE)) ?? [];
      if (places.length > 50) return null;
      for (const place of places) {
        if (!source.all.startsWith(text, place - i)) continue;
        const line = firstFrom(source.starts, place - i + 1) - 1;
        if (only !== null && only !== line) return null;
        only = line;
      }
    }
    return only;
  }

  /// The lines of the source, from 1. What the blocks know is not exact everywhere, such as in HTML, so the text is looked for
  /// around there.
  function linesOf(doc, model, { from, to }) {
    if (doc.source?.text !== doc.text) doc.source = { text: doc.text, lines: doc.text.replace(/^\uFEFF/, '').split('\n').map(plainLine) };
    const { lines } = doc.source;
    if (doc.linesModel !== model) {
      doc.linesModel = model;
      doc.lineOf = new Map();
      for (const block of doc.blocks) {
        for (const node of block.nodes) doc.lineOf.set(node, block.line);
        for (const { element, line } of block.marks ?? []) doc.lineOf.set(element, Math.max(line, 0));
      }
      model.breaks = [];
      for (let i = model.raw.indexOf('\n'); i >= 0; i = model.raw.indexOf('\n', i + 1)) model.breaks.push(i);
    }
    const line = (place) => {
      const offset = model.at[place];
      const part = model.parts[partAt(model, offset)];
      let element = part.node;
      while (element && element !== doc.root && !doc.lineOf.has(element)) element = element.parentNode;
      const base = Math.min(doc.lineOf.get(element) ?? 0, lines.length - 1);
      const first = element && firstPart(model, element);
      const next = firstFrom(model.breaks, offset);
      const near = base + (first ? next - firstFrom(model.breaks, first.start) : 0);
      // As much of its line as is before and behind it.
      const start = (model.breaks[next - 1] ?? -1) + 1, stop = model.breaks[next] ?? model.raw.length;
      const own = plain(model.raw.slice(Math.max(start, offset - 12), Math.min(stop, offset + 24)));
      const has = (i) => lines[i]?.includes(own);
      if (!own || has(near)) return near + 1;
      for (let i = 1; i <= 60; i++) {
        if (has(near + i)) return near + i + 1;
        if (has(near - i)) return near - i + 1;
      }
      return (onlyLine(doc, own) ?? Math.min(near, lines.length - 1)) + 1;
    };
    const [a, b] = [line(from), line(to - 1)];
    return [a, Math.max(a, b)];
  }
  function firstPart(model, element) {
    for (let node = element; node;) {
      const index = model.byNode.get(node);
      if (index !== undefined) return model.parts[index];
      // Into it, and on to the next one that is still in it.
      let next = node.firstChild;
      while (!next && node && node !== element) { next = node.nextSibling; if (!next) node = node.parentNode; }
      node = next;
    }
    return null;
  }

  // MARK: Places

  /// Finds all notes in the document as it is now. While its source is edited, nothing is kept of it: the text is not that of
  /// the file, and a note is not done because the user types there.
  function align(doc) {
    const state = all.get(doc.id);
    if (!state) return [];
    const model = modelOf(doc);
    state.model = model;
    // The version in which each note was seen last. What was there already is not what became of its text.
    const seen = doc.seen ??= new Map();
    const isFile = !isEditing(doc);
    const found = state.notes.map((note) => {
      const place = follow(model, note, seen.get(note.id));
      if (isFile && place.from !== null) seen.set(note.id, versionOf(model));
      const [line, endLine] = place.from === null ? [null, null] : linesOf(doc, model, place);
      return { id: note.id, was: note.phase, line, endLine, ...place };
    });
    state.places = found;
    if (!isFile) return [];
    found.forEach((place, i) => Object.assign(state.notes[i], { phase: place.phase, isLost: place.isLost, anchor: place.anchor, now: place.now }));
    return found.map(({ changes, to, ...rest }) => rest);
  }

  /// The app has the notes, and gets back where they are.
  function set(id, notes) {
    const doc = docs.get(id);
    if (!doc) return '[]';
    if (notes.length) all.set(id, { notes, places: [], model: null });
    else all.delete(id);
    const found = align(doc);
    paint();
    return JSON.stringify(found);
  }

  page.onFill = (doc) => {
    doc.model = null;
    if (all.has(doc.id)) {
      const found = align(doc);
      if (found.length) post({ id: doc.id, placed: JSON.stringify(found) });
    }
    if (writing?.doc === doc) moveWriting();
    if (doc === nekox.inside.current) paint();
  };
  let drawTimer = null;
  page.onDraw = (doc) => {
    // The text is the same, but some of its nodes are others.
    doc.model = null;
    clearTimeout(drawTimer);
    drawTimer = setTimeout(() => {
      paint();
      if (writing) put();
    }, 30);
  };

  // MARK: Colours

  const names = { open: 'nekox-note', done: 'nekox-note-done', current: 'nekox-note-current' };
  let painted = [];
  let boxes = null;
  // Safari 17.2 and macOS 14.2 have it.
  let hasHighlights = !!CSS.highlights;

  function paint() {
    const doc = nekox.inside.current;
    const state = doc && all.get(doc.id);
    const groups = { open: [], done: [], current: [] };
    if (state || writing) {
      const model = modelOf(doc);
      for (const [i, place] of (state?.places ?? []).entries()) {
        if (place.from === null) continue;
        if (place.phase === 'done') {
          const group = place.id === current ? groups.current : groups.done;
          if (place.id === current || state.notes[i].showsChange) group.push(...place.changes);
        } else (place.id === current && !writing ? groups.current : groups.open).push(place);
      }
      if (writing?.place && writing.doc === doc) groups.current.push(writing.place);
    }
    document.querySelectorAll('.noted').forEach((e) => e.classList.remove('noted', 'done', 'current'));
    painted = [];
    for (const [group, places] of Object.entries(groups)) {
      places.sort((a, b) => a.from - b.from);
      painted.push(...places.map((place) => ({ group, range: rangeOf(doc.model, place) })));
      // Highlights do not show on what is drawn.
      for (const place of places) {
        const last = doc.model.at[place.to - 1];
        for (let i = partAt(doc.model, doc.model.at[place.from]); i < doc.model.parts.length && doc.model.parts[i].start <= last; i++) {
          const { node } = doc.model.parts[i];
          if (node.nodeType === 1) node.classList.add('noted', ...(group === 'open' ? [] : [group]));
        }
      }
    }
    heights = null;
    if (hasHighlights) color();
    else paintBoxes();
  }

  /// Each highlight makes all text slower to draw, wherever it is. So there are only those around the window.
  let colored = { from: 0, to: 0 };
  /// Where they are in the page. Asked once, not while it scrolls.
  let heights = null;
  function color() {
    const y = scroller.scrollTop;
    colored = { from: y - 3 * innerHeight, to: y + 4 * innerHeight };
    heights ??= painted.map(({ range }) => {
      const box = range.getBoundingClientRect();
      // Without a height it is in something folded.
      return box.height ? [box.top + y, box.bottom + y] : [-Infinity, Infinity];
    });
    const near = painted.filter((_, i) => heights[i][1] > colored.from && heights[i][0] < colored.to);
    for (const [group, name] of Object.entries(names)) {
      const ranges = near.filter((p) => p.group === group).map((p) => p.range);
      if (ranges.length) CSS.highlights.set(name, Object.assign(new Highlight(...ranges), { priority: group === 'current' ? -1 : -2 }));
      else CSS.highlights.delete(name);
    }
  }

  /// Without highlights, boxes over the text, for as much of it as can be seen.
  function paintBoxes() {
    boxes ??= document.body.appendChild(Object.assign(document.createElement('div'), { id: 'nekox-marks' }));
    const found = [];
    for (const { group, range } of painted) {
      const frame = range.getBoundingClientRect();
      if (!frame.height || frame.bottom < -innerHeight || frame.top > 2 * innerHeight) continue;
      for (const box of range.getClientRects()) {
        const mark = document.createElement('i');
        mark.className = group;
        Object.assign(mark.style, { left: `${box.left + scrollX}px`, top: `${box.top + scrollY}px`, width: `${box.width}px`, height: `${box.height}px` });
        found.push(mark);
      }
    }
    boxes.replaceChildren(...found);
  }
  let boxTimer = null;
  const moved = () => {
    if (!painted.length) return;
    if (hasHighlights) {
      if (scroller.scrollTop - innerHeight < colored.from || scroller.scrollTop + 2 * innerHeight > colored.to) color();
      return;
    }
    clearTimeout(boxTimer);
    boxTimer = setTimeout(paintBoxes, 40);
  };
  addEventListener('scroll', moved, { passive: true });
  // Pictures come later, and something can be unfolded.
  new ResizeObserver(() => {
    colored = { from: 0, to: 0 };
    heights = null;
    moved();
  }).observe(document.body);

  // MARK: Going to a note

  const placeFor = (id) => {
    const doc = nekox.inside.current;
    const place = doc && all.get(doc.id)?.places.find((p) => p.id === id);
    return place && place.from !== null ? place : null;
  };
  function select(id, moves) {
    current = id;
    paint();
    const place = placeFor(id);
    if (place && moves) page.bring(rangeOf(modelOf(nekox.inside.current), place.changes[0] ?? place));
  }

  const boxOf = (unit) => unit.owner.getBoundingClientRect();
  /// The first unit that ends below this line of the window.
  function unitBelow(model, y) {
    let low = 0, high = model.units.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (boxOf(model.units[middle]).bottom <= y) low = middle + 1;
      else high = middle;
    }
    return Math.min(low, model.units.length - 1);
  }
  /// The note to begin with, seen from what is in the window.
  function nearest(offset) {
    const doc = nekox.inside.current;
    const state = doc && all.get(doc.id);
    if (!state) return null;
    const model = modelOf(doc);
    if (!model.units.length) return null;
    const top = model.units[unitBelow(model, 1)].from;
    const places = state.places.filter((p) => p.from !== null).sort((a, b) => a.from - b.from);
    return (offset > 0 ? places.find((p) => p.from >= top) ?? places[0] : places.findLast((p) => p.from < top) ?? places.at(-1))?.id ?? null;
  }

  document.addEventListener('click', (event) => {
    const doc = nekox.inside.current;
    if (!doc || event.target.closest?.('a[href], #nekox-note') || !doc.root.contains(event.target)) return;
    clicked = event.target;
    const state = all.get(doc.id);
    if (!state || !getSelection().isCollapsed) return;
    const range = document.caretRangeFromPoint(event.clientX, event.clientY);
    if (!range) return;
    const model = modelOf(doc);
    // The caret can be on either side of the letter.
    const place = placeOf(model, offsetOf(model, range, false));
    const hit = state.places.filter((p) => p.from !== null && (p.changes.length ? p.changes : [p]).some((c) => c.from <= place && place <= c.to))
      .sort((a, b) => (a.to - a.from) - (b.to - b.from))[0];
    if (hit) post({ id: doc.id, select: hit.id });
  });

  // MARK: Writing

  const field = document.createElement('div');
  field.id = 'nekox-note';
  const input = document.createElement('textarea');
  input.rows = 1;
  input.spellcheck = false;
  const keys = document.createElement('span');
  keys.append(...['↵', 'Esc'].map((key) => Object.assign(document.createElement('kbd'), { textContent: key })));
  field.append(input, keys);

  /// All of the unit, or all the lines of its code.
  function whole(model, index) {
    const { owner } = model.units[index];
    let [first, last] = [index, index];
    if (owner.tagName === 'PRE') {
      while (model.units[first - 1]?.owner === owner) first--;
      while (model.units[last + 1]?.owner === owner) last++;
    }
    return { from: model.units[first].from, to: model.units[last].to, first, last };
  }

  function selected(doc, model) {
    const selection = getSelection();
    if (!selection.rangeCount || selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    if (!range.intersectsNode(doc.root)) return null;
    const from = placeOf(model, offsetOf(model, range, false)), to = placeOf(model, offsetOf(model, range, true));
    return from < to ? { from, to } : null;
  }

  /// Without a selection: the paragraph with the last click, if that can still be seen, or else the one a third down the window.
  function here(model) {
    const isSeen = (box) => box.bottom > 0 && box.top < innerHeight;
    if (clicked?.isConnected) {
      const owner = clicked.closest(BLOCK);
      const index = model.units.findIndex((unit) => unit.owner === owner);
      if (index >= 0 && isSeen(boxOf(model.units[index]))) return whole(model, index);
    }
    return whole(model, unitBelow(model, innerHeight / 3));
  }

  /// `id` is for this one time in the field: a message can come late, when there is another.
  const state = () => JSON.stringify({ id: writing.id, note: writing.note, text: input.value, anchor: writing.anchor, line: writing.lines?.[0] ?? null, endLine: writing.lines?.[1] ?? null });
  const tell = (name) => post({ id: writing.doc.id, [name]: state() });
  const loaded = Date.now().toString(36);
  let count = 0;
  function aim(model, place) {
    writing.place = place;
    writing.seen = versionOf(model);
    writing.anchor = capture(model, place.from, place.to);
    writing.lines = linesOf(writing.doc, model, place);
  }

  function open(doc, options, text) {
    stop();
    writing = { id: `${loaded}-${++count}`, doc, note: null, place: null, anchor: null, isWhole: false, ...options };
    isComposing = false;
    composedAt = null;
    input.value = text;
    document.body.append(field);
    if (writing.place) aim(modelOf(doc), writing.place);
    getSelection().removeAllRanges();
    paint();
    put(true);
    input.focus({ preventScroll: true });
    input.setSelectionRange(text.length, text.length);
    return state();
  }
  /// A new one. Null if there is nothing to write about.
  function write() {
    const doc = nekox.inside.current;
    const model = doc && modelOf(doc);
    if (!model?.units.length || isEditing(doc)) return null;
    const place = selected(doc, model);
    return open(doc, { place: place ?? here(model), isWhole: !place }, '');
  }
  function edit(id, text) {
    const doc = nekox.inside.current;
    if (!doc || isEditing(doc)) return null;
    const place = placeFor(id);
    return open(doc, { note: id, place: place && { from: place.from, to: place.to } }, text);
  }

  /// The place for the field: below the paragraph, which makes room for it. In a table, or far above the end of a long block of
  /// code, there is none, and it lies on what comes next.
  function put(isNew = false) {
    if (!writing) return;
    giveBack();
    if (!field.isConnected) document.body.append(field);
    input.style.height = 'auto';
    input.style.height = `${input.scrollHeight}px`;
    if (!writing.place) {
      const frame = writing.doc.root.getBoundingClientRect();
      Object.assign(field.style, { position: 'fixed', left: `${frame.left + 36}px`, top: '16px', width: `${Math.min(frame.width - 72, 560)}px` });
      return;
    }
    const model = modelOf(writing.doc);
    const { owner } = model.units[unitAt(model, writing.place.to - 1)];
    const text = rangeOf(model, writing.place).getBoundingClientRect();
    const box = owner.getBoundingClientRect();
    const nested = owner.tagName === 'LI' ? [...owner.children].find((e) => /^[UO]L$/.test(e.tagName) && e.getBoundingClientRect().top >= text.bottom - 4) : null;
    const isApart = owner.tagName === 'TR' || (owner.tagName === 'PRE' && box.bottom - text.bottom > 160);
    const bottom = isApart ? text.bottom : nested ? nested.getBoundingClientRect().top : box.bottom;
    const width = Math.min(Math.max(Math.min(box.width, 560), 260), innerWidth - 24);
    const left = Math.min(Math.max(box.left, 12), innerWidth - width - 12);
    Object.assign(field.style, { position: 'absolute', left: `${left + scrollX}px`, top: `${bottom + scrollY + 8}px`, width: `${width}px` });
    if (!isApart) {
      const [element, side] = nested ? [nested, 'marginTop'] : [owner, 'marginBottom'];
      writing.room = { element, side, was: element.style[side] };
      element.style[side] = `${parseFloat(getComputedStyle(element)[side]) + field.offsetHeight + 16}px`;
    }
    const own = field.getBoundingClientRect();
    if (isNew && own.bottom > innerHeight - 16) scroller.scrollBy({ top: own.bottom - innerHeight + 24, behavior: 'instant' });
    else if (isNew && text.top < 0) scroller.scrollBy({ top: Math.max(text.top - 24, own.bottom - innerHeight + 24), behavior: 'instant' });
  }
  function giveBack() {
    const room = writing?.room;
    if (room) room.element.style[room.side] = room.was;
    if (writing) writing.room = null;
  }

  function stop() {
    if (!writing) return;
    giveBack();
    writing = null;
    field.remove();
    paint();
  }
  function cancel() {
    post({ id: writing.doc.id, stopped: writing.id });
    stop();
  }
  /// What was written goes to the app. Nothing is no note. With an ID, only that one.
  function finish(id = null) {
    if (!writing || (id !== null && writing.id !== id)) return;
    if (!input.value.trim()) return cancel();
    tell('written');
    stop();
  }

  /// The document has another text while the note is written.
  function moveWriting() {
    giveBack();
    if (!writing.anchor) return;
    const model = modelOf(writing.doc);
    const { from, to } = follow(model, { phase: 'draft', anchor: writing.anchor }, writing.seen);
    if (from === null) writing.place = null;
    else aim(model, { from, to });
    tell('writing');
    put();
  }

  function step(offset) {
    // Its paragraph can have gone away.
    if (!writing.place) return;
    const model = modelOf(writing.doc);
    const { first, last } = whole(model, unitAt(model, writing.place.from));
    const next = offset > 0 ? last + 1 : first - 1;
    if (!model.units[next]) return;
    aim(model, whole(model, next));
    paint();
    put(true);
    tell('writing');
  }

  /// The input method takes keys for itself while it puts a word together, and the one that ends the word as well. In WebKit
  /// the end of the word comes before that key.
  let isComposing = false, composedAt = null;
  input.addEventListener('compositionstart', () => { isComposing = true; });
  input.addEventListener('compositionend', () => {
    isComposing = false;
    composedAt = performance.now();
  });
  function isForInputMethod(event) {
    const endsWord = composedAt !== null && performance.now() - composedAt < 100;
    composedAt = null;
    // 229 is what WebKit sends with the key that ends a word.
    return isComposing || endsWord || event.isComposing || event.keyCode === 229;
  }

  input.addEventListener('input', () => {
    put();
    tell('writing');
    if (composedAt !== null) composedAt = performance.now();
  });
  input.addEventListener('keydown', (event) => {
    if (isForInputMethod(event)) return;
    if (event.key === 'Enter' && event.altKey) document.execCommand('insertText', false, '\n');
    else if (event.key === 'Enter' && !event.shiftKey) finish();
    else if (event.key === 'Escape') cancel();
    else if ((event.key === 'ArrowDown' || event.key === 'ArrowUp') && writing.isWhole && !input.value) step(event.key === 'ArrowDown' ? 1 : -1);
    else return;
    event.preventDefault();
  });
  document.addEventListener('mousedown', (event) => {
    if (writing && !field.contains(event.target)) finish();
  }, true);
  addEventListener('resize', () => { put(); moved(); });

  return {
    set, write, edit, select, nearest, stop, finish, paint,
    drop: (id) => { all.delete(id); },
    // For the tests.
    writing: () => (writing ? { text: input.value, quote: writing.anchor?.quote ?? null } : null),
    type: (text) => { input.value = text; input.dispatchEvent(new Event('input')); },
    press: (key, more) => input.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...more })),
    compose: (name) => input.dispatchEvent(new CompositionEvent(name, { bubbles: true })),
    linesOf: (place) => linesOf(nekox.inside.current, modelOf(nekox.inside.current), place),
    ranges: (group) => painted.filter((p) => p.group === group).map((p) => p.range.toString()),
    colored: () => Object.values(names).flatMap((name) => [...CSS.highlights.get(name) ?? []]).map(String),
    withoutHighlights: () => { hasHighlights = false; Object.values(names).forEach((name) => CSS.highlights?.delete(name)); paint(); },
  };
})();
