// The paragraph the user is at, and going from one to the next. After notes.js, in the same world. A paragraph is what a note
// can be written on: a heading, a list item, a row of a table, a block of code. Nothing in the document itself changes for it.
nekox.caret = (() => {
  'use strict';

  const { versionOf, capture, locate, unitAt } = nekoxAlign;
  const { inside, notes: { text } } = nekox;
  const scroller = document.scrollingElement;
  const isCalm = matchMedia('(prefers-reduced-motion: reduce)');
  const isEditing = (doc) => nekox.editor?.isOpen(doc.id) === true;

  // MARK: Paragraphs

  /// Goes up when something is folded or unfolded.
  let folds = 0;
  function isFolded(owner) {
    if (owner.closest('[hidden]')) return true;
    for (let d = owner.closest('details:not([open])'); d; d = d.parentElement.closest('details:not([open])')) {
      if (![...d.children].find((e) => e.tagName === 'SUMMARY')?.contains(owner)) return true;
    }
    return false;
  }

  /// Each paragraph that can be seen. The lines of a block of code are one.
  function stopsOf(doc) {
    const model = text.modelOf(doc);
    if (model.stops?.folds === folds) return model.stops;
    const stops = [], { units } = model;
    const hasFolds = doc.root.querySelector('details:not([open]), [hidden]') !== null;
    for (let first = 0, last; first < units.length; first = last + 1) {
      const { owner } = units[first];
      last = first;
      if (owner.tagName === 'PRE') while (units[last + 1]?.owner === owner) last++;
      if (!hasFolds || !isFolded(owner)) stops.push({ first, last, owner, from: units[first].from, to: units[last].to });
    }
    return model.stops = Object.assign(stops, { folds, model });
  }

  /// The first for which this holds. It has to hold for all behind that one too.
  function firstWhere(stops, holds) {
    let low = 0, high = stops.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (holds(stops[middle])) high = middle;
      else low = middle + 1;
    }
    return low;
  }
  /// The one with this unit, or the one before if it is folded away.
  const indexOf = (stops, unit) => Math.max(firstWhere(stops, (stop) => stop.first > unit) - 1, 0);

  /// Where it is in the window. A list item ends where the list in it begins.
  function boxOf(stops, { first, last, owner, from, to }) {
    const { model } = stops, box = owner.getBoundingClientRect();
    const isInside = (index) => model.units[index] !== undefined && owner.contains(model.units[index].owner);
    const [before, after] = [isInside(first - 1), isInside(last + 1)];
    if (!before && !after) return { top: box.top, bottom: box.bottom };
    const own = text.rangeOf(model, { from, to }).getBoundingClientRect();
    return { top: before ? own.top : box.top, bottom: after ? own.bottom : box.bottom };
  }

  /// Enough of it to see that it is there. `by` is how much further the window will be.
  const isSeen = ({ top, bottom }, by = 0) => {
    const least = Math.min(24, bottom - top);
    return bottom - by >= least && top - by <= innerHeight - least && bottom > top;
  };

  // MARK: Where it is

  /// The unit that has become of the one it was at, in another version of the document, and whether that is the same one.
  function follow(doc, model) {
    const { caret } = doc, old = caret.stops.model;
    const at = (unit, isSame = true) => ({ unit, isSame });
    if (old.raw === model.raw) return at(caret.first);
    if (doc.root.contains(caret.owner)) {
      const isOwn = (unit) => unit.owner === caret.owner;
      const index = model.units.findIndex((unit) => isOwn(unit) && unit.text === old.units[caret.first].text);
      return at(index >= 0 ? index : Math.max(model.units.findIndex(isOwn), 0));
    }
    const found = locate(model, capture(old, caret.from, caret.to), versionOf(old));
    if (found.kind !== 'gone') return at(unitAt(model, found.from));
    // It is gone. What came behind it is in its place now.
    for (let i = 1; i <= 200; i++) {
      for (const unit of [old.units[caret.last + i], old.units[caret.first - i]]) {
        const same = unit && model.byText.get(unit.text);
        if (same?.length === 1) return at(same[0], false);
      }
    }
    return at(Math.min(caret.first, model.units.length - 1), false);
  }

  /// All paragraphs and the index of the current one, or null if there is none.
  function find(doc) {
    if (!doc || doc.text === null) return null;
    const stops = stopsOf(doc);
    if (!stops.length) return null;
    if (doc.caret?.stops !== stops) {
      const { unit, isSame } = doc.caret ? follow(doc, stops.model) : { unit: 0, isSame: true };
      keep(doc, stops, indexOf(stops, unit));
      doc.caret.isSame = isSame;
    }
    return { stops, index: doc.caret.index };
  }
  const keep = (doc, stops, index) => { doc.caret = { ...stops[index], stops, index }; };
  const shown = () => {
    const doc = inside.current;
    return doc && !isEditing(doc) ? find(doc) : null;
  };

  // MARK: Look

  const mark = document.createElement('div');
  mark.id = 'nekox-caret';
  /// Where it was in the window last, to keep it there when the width changes.
  let seenAt = null;
  let look = '';

  function paint(glides = false) {
    const at = shown();
    if (!at) {
      seenAt = null;
      look = '';
      return mark.remove();
    }
    const { stops, index } = at;
    const box = boxOf(stops, stops[index]);
    const page = inside.current.root.getBoundingClientRect(), wide = stops[index].owner.closest('.wide')?.getBoundingClientRect();
    // Beside the text. A table can be wider than that.
    const left = Math.min(page.left + 20, (wide?.left ?? Infinity) - 16), right = Math.max(page.right - 20, (wide?.right ?? -Infinity) + 16);
    seenAt = isSeen(box) ? box.top : null;
    const values = [`translate(${left + scrollX}px, ${box.top + scrollY - 4}px)`, `${right - left}px`, `${box.bottom - box.top + 8}px`];
    if (look === values.join() && mark.isConnected) return;
    look = values.join();
    mark.style.transitionDuration = glides && mark.isConnected && !isCalm.matches ? '' : '0s';
    [mark.style.transform, mark.style.width, mark.style.height] = values;
    if (!mark.isConnected) document.body.append(mark);
  }

  function put(at, index, glides = false) {
    if (index !== at.index) keep(inside.current, at.stops, index);
    paint(glides);
  }

  // MARK: Scrolling

  const LINE = 58;
  /// Where the window is going, so that the next key goes on from there, and when it moved last.
  let goal = null, movedAt = 0;
  const topNow = () => {
    if (goal !== null && performance.now() - movedAt > 500) goal = null;
    return goal ?? scroller.scrollTop;
  };
  const clamp = (top) => Math.min(Math.max(Math.round(top), 0), Math.max(scroller.scrollHeight - innerHeight, 0));
  function scrollTo(top, isInstant) {
    top = clamp(top);
    goal = null;
    if (isInstant || isCalm.matches) return scroller.scrollTo({ top, behavior: 'instant' });
    if (Math.abs(top - scroller.scrollTop) < 1) return scroller.scrollTo({ top, behavior: 'instant' });
    goal = top;
    movedAt = performance.now();
    scroller.scrollTo({ top, behavior: 'smooth' });
  }
  /// At once to where it is going, before anything is measured.
  function settle() {
    if (goal !== null) scrollTo(goal, true);
  }

  addEventListener('wheel', () => { goal = null; }, { passive: true });
  addEventListener('scroll', () => {
    if (goal !== null) {
      const isThere = Math.abs(scroller.scrollTop - topNow()) <= 1;
      movedAt = performance.now();
      if (goal !== null && !isThere) return;
      goal = null;
    }
    const at = shown();
    if (!at) return;
    const { stops, index } = at;
    const box = boxOf(stops, stops[index]);
    seenAt = isSeen(box) ? box.top : null;
    // The note that is being written stays where it is.
    if (seenAt !== null || nekox.notes.isWriting()) return;
    const next = box.top < 0 ? firstWhere(stops, (stop) => boxOf(stops, stop).bottom > 0) : firstWhere(stops, (stop) => boxOf(stops, stop).bottom > innerHeight);
    const found = inSight(stops, Math.min(next, stops.length - 1), 0);
    if (isSeen(boxOf(stops, stops[found]))) put(at, found);
  }, { passive: true });

  /// The nearest one from here that will be in the window.
  function inSight(stops, index, by) {
    for (let last = 0; ;) {
      const box = boxOf(stops, stops[index]);
      if (isSeen(box, by)) return index;
      const side = box.top - by > innerHeight / 2 ? -1 : 1;
      // Nothing between the two.
      if (side === -last || !stops[index + side]) return index;
      index += last = side;
    }
  }

  // MARK: Moving

  /// How far to scroll so that it is in the window, with some lines around it. A long one begins at the side where the user
  /// comes from.
  function shiftFor({ top, bottom }, direction) {
    const margin = innerHeight * 0.18;
    const [start, end] = [top - margin, bottom - innerHeight + margin];
    if (direction > 0) return end > 0 ? Math.max(Math.min(start, end), 0) : top < 0 ? start : 0;
    return start < 0 ? Math.min(Math.max(start, end), 0) : bottom > innerHeight ? end : 0;
  }

  /// To the next one. Nothing is passed that was not in the window: a long paragraph scrolls first, and so does a picture that
  /// is no paragraph.
  function step(at, direction, isRepeat) {
    const { stops, index } = at;
    const top = topNow(), ahead = top - scroller.scrollTop;
    const place = (i) => {
      const box = boxOf(stops, stops[i]);
      return { top: box.top - ahead, bottom: box.bottom - ahead };
    };
    const own = place(index);
    const go = (by) => scrollTo(top + by, isRepeat);
    const isHere = isSeen(own);
    const rest = direction > 0 ? own.bottom - innerHeight : -own.top;
    if (isHere && rest > 1 && own.bottom - own.top > innerHeight * 0.64) return go(direction * Math.min(LINE, rest + innerHeight * 0.18));
    // On the way back to it, such as from the middle of a large picture.
    const isAhead = !isHere && (own.top < 0 ? -1 : 1) === direction;
    let next = isAhead ? index : index + direction, box = null;
    while (stops[next] && (box = place(next)).bottom <= box.top) next += direction;
    if (!stops[next]) {
      const end = inside.current.root.lastElementChild.getBoundingClientRect().bottom - ahead - innerHeight + 40;
      return go(direction > 0 ? Math.min(Math.max(end, 0), LINE) : -LINE);
    }
    const most = innerHeight * 0.8;
    let by = shiftFor(box, direction);
    if (by * direction > most) by = direction * most;
    go(by);
    if (isSeen(box, by)) put(at, next, !isRepeat);
  }

  /// Scrolls, and the caret stays at the same height in the window, as in Vim.
  function leap(at, by, isRepeat) {
    const { stops, index } = at;
    const top = topNow(), ahead = top - scroller.scrollTop, target = clamp(top + by);
    const wanted = Math.min(Math.max(boxOf(stops, stops[index]).top - ahead, 0), innerHeight) + by;
    let next = Math.min(firstWhere(stops, (stop) => boxOf(stops, stop).bottom - ahead > wanted), stops.length - 1);
    if (next === index && target === top) next = Math.min(Math.max(index + Math.sign(by), 0), stops.length - 1);
    next = inSight(stops, next, target - scroller.scrollTop);
    scrollTo(target, isRepeat);
    put(at, next, !isRepeat);
  }

  function toHeading(at, direction) {
    const { stops, index } = at;
    const isHeading = (stop) => stop.owner.closest('h1,h2,h3,h4,h5,h6') !== null;
    const next = direction > 0 ? stops.findIndex((stop, i) => i > index && isHeading(stop)) : stops.findLastIndex((stop, i) => i < index && isHeading(stop));
    if (next < 0) return;
    scrollTo(scroller.scrollTop + boxOf(stops, stops[next]).top - 18, false);
    put(at, next, true);
  }

  function toEnd(at) {
    // The page goes on below the text, so that the end of it can be read at eye level.
    const last = inside.current.root.lastElementChild?.getBoundingClientRect().bottom ?? 0;
    scrollTo(scroller.scrollTop + last - innerHeight + 40, true);
    if (at) put(at, at.stops.length - 1);
  }

  /// Without a paragraph, such as with nothing but a picture, the page only scrolls.
  const moves = {
    down: (r, at) => (at ? step(at, 1, r) : scrollTo(topNow() + LINE, r)),
    up: (r, at) => (at ? step(at, -1, r) : scrollTo(topNow() - LINE, r)),
    lineDown: (r) => scrollTo(topNow() + LINE, r),
    lineUp: (r) => scrollTo(topNow() - LINE, r),
    halfDown: (r, at) => (at ? leap(at, innerHeight / 2, r) : scrollTo(topNow() + innerHeight / 2, r)),
    halfUp: (r, at) => (at ? leap(at, -innerHeight / 2, r) : scrollTo(topNow() - innerHeight / 2, r)),
    pageDown: (r, at) => (at ? leap(at, innerHeight - LINE, r) : scrollTo(topNow() + innerHeight - LINE, r)),
    pageUp: (r, at) => (at ? leap(at, LINE - innerHeight, r) : scrollTo(topNow() + LINE - innerHeight, r)),
    top: (_, at) => {
      scrollTo(0, true);
      if (at) put(at, 0);
    },
    bottom: (_, at) => toEnd(at),
    nextHeading: (_, at) => at && toHeading(at, 1),
    previousHeading: (_, at) => at && toHeading(at, -1),
  };
  function move(name, isRepeat) {
    if (inside.current) moves[name]?.(isRepeat, shown());
  }

  // MARK: Going somewhere else

  /// To the paragraph where this range begins. Whoever calls it has scrolled there.
  function toRange(range) {
    goal = null;
    // It can have been unfolded for that just now.
    folds++;
    const at = shown();
    if (!at) return;
    const { model } = at.stops;
    const place = text.placeOf(model, text.offsetOf(model, range, false));
    put(at, indexOf(at.stops, unitAt(model, Math.min(place, model.at.length - 1))));
  }
  function toElement(element) {
    const range = document.createRange();
    range.selectNode(element);
    toRange(range);
  }

  document.addEventListener('click', (event) => {
    const at = shown();
    const { target } = event;
    if (!at || target.closest?.('a[href], #nekox-note') || !inside.current.root.contains(target)) return;
    goal = null;
    const { stops } = at;
    const owner = target.closest(text.BLOCK);
    const own = stops.flatMap((stop, i) => (stop.owner === owner ? [i] : []));
    // Beside the text, or between two paragraphs.
    const below = own.find((i) => boxOf(stops, stops[i]).bottom > event.clientY) ?? own.at(-1)
      ?? Math.min(firstWhere(stops, (stop) => boxOf(stops, stop).bottom > event.clientY), stops.length - 1);
    put(at, below, true);
  });
  document.addEventListener('toggle', () => {
    folds++;
    paint();
  }, true);

  // MARK: The editor

  /// The line of the source, from 1, where this one begins.
  function lineOf(doc, stops, stop) {
    const [line] = text.linesOf(doc, stops.model, stop);
    // Its title is not in the source.
    return stop.owner.matches('.alert-title') ? (doc.lineOf.get(stop.owner.parentElement) ?? line - 1) + 1 : line;
  }
  /// For the editor: the line, and how far down in the window it is. Null without a paragraph.
  function line(doc) {
    const at = find(doc);
    if (!at) return null;
    const { stops, index } = at, { model } = stops, stop = stops[index];
    if (doc !== inside.current) return { line: lineOf(doc, stops, stop), y: null };
    settle();
    const { top, bottom } = boxOf(stops, stop);
    if (top < 0 && bottom > 0) {
      // In the middle of a long block of code, the line at the top of the window.
      const topOf = (unit) => text.rangeOf(model, unit).getBoundingClientRect().top;
      const unit = model.units.slice(stop.first, stop.last + 1).find((unit) => topOf(unit) >= 0);
      if (unit) return { line: text.linesOf(doc, model, unit)[0], y: topOf(unit) };
    }
    return { line: lineOf(doc, stops, stop), y: Math.max(top, 0) };
  }

  /// To the paragraph with this line of the source, from 1, and with that at this height in the window.
  function toLine(doc, line, y) {
    const at = find(doc);
    if (!at) return;
    const { stops } = at, { model } = stops, { blocks } = doc;
    const isIn = (block, stop) => {
      const { node } = model.parts[text.partAt(model, model.at[stop.from])];
      return block.nodes.some((own) => own.contains(node));
    };
    // The fence is above the text.
    const start = (stop) => lineOf(doc, stops, stop) - (stop.owner.matches('pre, section, .mermaid-source') ? 1 : 0);
    let best = null;
    const look = (own) => {
      for (const stop of own) {
        const from = start(stop);
        if (from <= line && (!best || from > best.from)) best = { from, stop };
      }
    };
    // Footnotes are at the end, wherever they are in the source.
    const isNote = (block) => block.nodes.some((node) => node.nodeType === 1 && node.matches('.footnotes'));
    const [body, foot] = [blocks.filter((b) => !isNote(b)), blocks.filter(isNote)];
    for (let i = body.findLastIndex((b) => b.line < line); i >= 0 && !best; i--) look(stops.filter((stop) => isIn(body[i], stop)));
    foot.forEach((block) => look(stops.filter((stop) => isIn(block, stop))));
    const stop = best?.stop ?? stops[0];
    keep(doc, stops, stops.indexOf(stop));
    if (doc !== inside.current) return;
    // The line itself, in a long block of code.
    let unit = stop.first, passed = (best?.from ?? line) + 1;
    while (unit < stop.last) {
      // Blank ones are no units.
      passed += model.raw.slice(model.units[unit].rawFrom, model.units[unit + 1].rawFrom).split('\n').length - 1;
      if (passed > line) break;
      unit++;
    }
    const top = unit === stop.first ? boxOf(stops, stop).top : text.rangeOf(model, model.units[unit]).getBoundingClientRect().top;
    scrollTo(scroller.scrollTop + top - Math.min(Math.max(y ?? innerHeight * 0.18, 18), innerHeight * 0.7), true);
    paint();
  }

  // MARK: Staying in place

  /// Before the page changes. Returns what says afterwards how far the paragraph has moved, or null if it cannot be seen.
  function hold() {
    settle();
    const doc = inside.current, at = shown();
    // At the start of the document the user stays there.
    if (!at || (at.index === 0 && scroller.scrollTop <= 0)) return null;
    const { stops, index } = at, { owner } = stops[index];
    if (!isSeen(boxOf(stops, stops[index]))) return null;
    const before = owner.getBoundingClientRect().top;
    return () => {
      if (doc.root.contains(owner)) return owner.getBoundingClientRect().top - before;
      const now = find(doc);
      // Another one is in its place, and that does not have to be at the same height.
      return now && doc.caret.isSame ? now.stops[now.index].owner.getBoundingClientRect().top - before : null;
    };
  }

  /// How far it has moved since it was painted, by another width of the page. Null if it was not in the window.
  function drift() {
    const at = seenAt === null ? null : shown();
    return at ? boxOf(at.stops, at.stops[at.index]).top - seenAt : null;
  }
  new ResizeObserver(() => paint()).observe(document.body);

  return {
    paint, move, toRange, toElement, line, toLine, hold, drift, settle,
    /// For the notes: the current one, and the one beside it, with where they are in the text.
    place: () => {
      const at = shown();
      return at && at.stops[at.index];
    },
    next: (offset) => {
      const at = shown();
      if (!at?.stops[at.index + offset]) return null;
      put(at, at.index + offset);
      return at.stops[at.index + offset];
    },
    // For the tests.
    state: () => {
      const at = shown();
      if (!at || !mark.isConnected) return null;
      const { stops, index } = at, own = boxOf(stops, stops[index]), box = mark.getBoundingClientRect();
      return {
        index, count: stops.length, tag: stops[index].owner.tagName, text: stops[index].owner.innerText.trim(),
        top: own.top, bottom: own.bottom, isSeen: isSeen(own), left: box.left,
        isMarked: getComputedStyle(mark).display !== 'none' && Math.abs(box.top + 4 - own.top) < 1 && Math.abs(box.bottom - 4 - own.bottom) < 1,
      };
    },
  };
})();
