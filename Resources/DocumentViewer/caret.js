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
  function isFolded(node) {
    const element = node.nodeType === 1 ? node : node.parentElement;
    if (element.closest('[hidden]')) return true;
    for (let d = element.closest('details:not([open])'); d; d = d.parentElement.closest('details:not([open])')) {
      if (![...d.children].find((e) => e.tagName === 'SUMMARY')?.contains(node)) return true;
    }
    return false;
  }

  /// Where its text begins in the page.
  const nodeOf = (model, { from }) => model.parts[text.partAt(model, model.at[from])].node;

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
      if (!hasFolds || !isFolded(nodeOf(model, units[first]))) stops.push({ first, last, owner, from: units[first].from, to: units[last].to });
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
    // Text right in the document is only as high as itself.
    const isRoot = owner.tagName === 'ARTICLE';
    const isInside = (index) => isRoot || (model.units[index] !== undefined && owner.contains(model.units[index].owner));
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
      if (index >= 0) return at(index);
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
  /// Where the window is going, so that the next key goes on from there, and when it set out and moved last.
  let goal = null, leftAt = 0, movedAt = 0;
  let lastTop = 0, arrival = null;
  const topNow = () => {
    if (goal !== null && performance.now() - movedAt > 500) goal = null;
    return goal ?? scroller.scrollTop;
  };
  const clamp = (top) => Math.min(Math.max(Math.round(top), 0), Math.max(scroller.scrollHeight - innerHeight, 0));
  function scrollTo(top, isInstant) {
    top = clamp(top);
    forget();
    if (isInstant || isCalm.matches) return scroller.scrollTo({ top, behavior: 'instant' });
    if (Math.abs(top - scroller.scrollTop) < 1) return scroller.scrollTo({ top, behavior: 'instant' });
    goal = top;
    leftAt = movedAt = performance.now();
    scroller.scrollTo({ top, behavior: 'smooth' });
  }
  /// The next scroll has nothing to do with the last one.
  function forget() {
    goal = null;
    clearTimeout(arrival);
    lastTop = scroller.scrollTop;
  }
  /// At once to where it is going, before anything is measured.
  function settle() {
    if (goal !== null) scrollTo(goal, true);
  }

  /// Right here, because the user does something else.
  function halt() {
    if (goal === null) return;
    forget();
    scroller.scrollTo({ top: lastTop, behavior: 'instant' });
  }

  addEventListener('wheel', () => { goal = null; }, { passive: true });
  document.addEventListener('mousedown', halt, true);
  addEventListener('scroll', () => {
    const top = scroller.scrollTop, was = lastTop;
    lastTop = top;
    clearTimeout(arrival);
    if (goal !== null) {
      const left = Math.abs(topNow() - top);
      movedAt = performance.now();
      // Whoever goes the other way or stops before the end has the scroll bar in hand. A scroll that turns another one round
      // first goes on a little as before.
      if (goal !== null && left > 1 && (left <= Math.abs(goal - was) || movedAt - leftAt < 150)) {
        arrival = setTimeout(() => {
          goal = null;
          comeAlong();
        }, 300);
        return;
      }
      goal = null;
    }
    comeAlong();
  }, { passive: true });
  /// To the nearest one in the window, if it is not there any more.
  function comeAlong() {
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
  }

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
      const end = endOf(at) - ahead - innerHeight + 40;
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

  /// The page goes on below the text, so that the end of it can be read at eye level.
  function endOf(at) {
    const last = inside.current.root.lastElementChild?.getBoundingClientRect().bottom ?? 0;
    return at ? Math.max(last, boxOf(at.stops, at.stops.at(-1)).bottom) : last;
  }
  function toEnd(at) {
    scrollTo(scroller.scrollTop + endOf(at) - innerHeight + 40, true);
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
    halt();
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
    halt();
    const { stops } = at, { clientY: y } = event;
    const owner = target.closest(text.BLOCK);
    const isHit = (stop) => {
      if (stop.owner !== owner) return false;
      // One that no mouse has made is nowhere.
      if (event.detail === 0) return true;
      const { top, bottom } = boxOf(stops, stop);
      return top <= y && y < bottom;
    };
    const own = stops.findIndex(isHit);
    // Beside the text, or between two paragraphs.
    const below = own >= 0 ? own : Math.min(firstWhere(stops, (stop) => boxOf(stops, stop).bottom > y), stops.length - 1);
    put(at, below, true);
  });
  document.addEventListener('toggle', () => {
    folds++;
    paint();
  }, true);

  // MARK: The editor

  /// The line of the source, from 1, where each of them begins. That of a block of code or a formula is the fence.
  function linesOf(doc, stops) {
    if (stops.lines && stops.linesText === doc.text) return stops.lines;
    const { model } = stops, starts = text.startsOf(doc, model);
    const lines = stops.map((stop) => {
      const { first, owner } = stop;
      const element = owner.tagName === 'PRE' && !starts.has(owner) ? owner.querySelector('code') : owner;
      const title = owner.previousElementSibling;
      // Not in the source: it stands for the first line of its block, and what is below begins one further down.
      if (owner.matches('.alert-title')) return starts.has(owner.parentElement) ? starts.get(owner.parentElement) + 1 : null;
      if (title?.matches('.alert-title') && starts.get(owner) === starts.get(owner.parentElement)) return starts.get(owner) + 2;
      const isFirst = owner !== doc.root && !(first > 0 && owner.contains(model.units[first - 1].owner));
      return isFirst && starts.has(element) ? starts.get(element) + 1 : null;
    });
    // The others are found by their text, and are between those around them. Footnotes know their own.
    const limits = [];
    for (let i = lines.length - 1, next = Infinity; i >= 0; i--) {
      if (!stops[i].owner.closest('.footnotes')) next = lines[i] ?? next;
      limits[i] = next;
    }
    let last = 1;
    lines.forEach((line, i) => {
      if (line === null) {
        const own = text.linesOf(doc, model, stops[i])[0] - (isBlock(stops[i]) ? 1 : 0);
        lines[i] = Math.max(Math.min(own, limits[i]), Math.min(last, limits[i]));
      }
      last = lines[i];
    });
    stops.linesText = doc.text;
    return stops.lines = lines;
  }
  const isBlock = ({ owner }) => owner.matches('pre, section, .mermaid-source');

  /// For the editor: the line, and how far down in the window it is. Null without a paragraph.
  function line(doc) {
    const at = find(doc);
    if (!at) return null;
    const { stops, index } = at, { model } = stops, stop = stops[index];
    const own = isBlock(stop) ? text.linesOf(doc, model, stop)[0] : linesOf(doc, stops)[index];
    if (doc !== inside.current) return { line: own, y: null };
    settle();
    const { top, bottom } = boxOf(stops, stop);
    if (top < 0 && bottom > 0) {
      // In the middle of a long block of code, the line at the top of the window.
      const topOf = (unit) => text.rangeOf(model, unit).getBoundingClientRect().top;
      const unit = model.units.slice(stop.first, stop.last + 1).find((unit) => topOf(unit) >= 0);
      if (unit && stop.first !== stop.last) return { line: text.linesOf(doc, model, unit)[0], y: topOf(unit) };
    }
    return { line: own, y: Math.max(top, 0) };
  }

  /// To the paragraph with this line of the source, from 1, and with that at this height in the window. With `stays` it is the
  /// one it was at, which can have others on the same line.
  function toLine(doc, line, y, stays) {
    const at = find(doc);
    if (!at) return;
    const { stops } = at, { model } = stops, lines = linesOf(doc, stops);
    // The last one that begins there or above. Footnotes are at the end, wherever they are in the source.
    let index = -1;
    lines.forEach((start, i) => { if (start <= line && (index < 0 || start > lines[index])) index = i; });
    index = stays ? at.index : Math.max(index, 0);
    keep(doc, stops, index);
    if (doc !== inside.current) {
      doc.caretTop = innerHeight * 0.18;
      return;
    }
    // The line itself, in a long block of code.
    const stop = stops[index];
    let unit = stop.first, passed = stop.first === stop.last ? line : text.linesOf(doc, model, stop)[0];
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
  function hold(isText) {
    settle();
    const doc = inside.current, at = shown();
    // At the start of the document the user stays there, whatever is drawn above it.
    if (!at || (!isText && at.index === 0 && scroller.scrollTop <= 0)) return null;
    const { stops, index } = at, { owner } = stops[index];
    const { top } = boxOf(stops, stops[index]), before = owner.getBoundingClientRect().top;
    if (seenTop(at) === null) return null;
    return () => {
      if (owner !== doc.root && doc.root.contains(owner)) return owner.getBoundingClientRect().top - before;
      // What is drawn in it is the same text, but its places are not known yet.
      if (!isText) return null;
      const now = find(doc);
      // Another one is in its place, and that does not have to be at the same height.
      return now && doc.caret.isSame ? boxOf(now.stops, now.stops[now.index]).top - top : null;
    };
  }
  const seenTop = ({ stops, index }) => {
    const box = boxOf(stops, stops[index]);
    return isSeen(box) ? box.top : null;
  };

  /// Another document comes to the front, and this one is where it was once it is back.
  function goAway(doc) {
    settle();
    const at = shown();
    doc.caretTop = at && seenTop(at);
  }
  function comeBack(doc) {
    const at = (doc.caretTop ?? null) === null ? null : shown();
    if (!at) return;
    const moved = boxOf(at.stops, at.stops[at.index]).top - doc.caretTop;
    if (Math.abs(moved) >= 1) scroller.scrollBy({ top: moved, behavior: 'instant' });
    paint();
  }

  /// How far it has moved since it was painted, by another width of the page. Null if it was not in the window.
  function drift() {
    const at = seenAt === null ? null : shown();
    return at ? boxOf(at.stops, at.stops[at.index]).top - seenAt : null;
  }
  new ResizeObserver(() => paint()).observe(document.body);

  return {
    paint, move, toRange, toElement, line, toLine, hold, goAway, comeBack, drift, settle, halt,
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
