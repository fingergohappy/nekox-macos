// Finds the text of a note again after the document has changed. Knows nothing of the page, only its text.
//
// White space does not count, so that a paragraph with other line breaks is still the same. Positions are therefore those
// in the text without it.
globalThis.nekoxAlign = (() => {
  'use strict';

  const CONTEXT = 48;
  const strip = (text) => text.replace(/\s+/g, '');
  const isSpace = (c) => c === 32 || (c >= 9 && c <= 13) || c === 0xA0 || c === 0x3000 || c === 0xFEFF
    || c === 0x1680 || (c >= 0x2000 && c <= 0x200A) || c === 0x2028 || c === 0x2029 || c === 0x202F || c === 0x205F;
  const push = (map, key, value) => { const all = map.get(key); if (all) all.push(value); else map.set(key, [value]); };

  /// A document as its units: a paragraph, a list item, a row of a table or a line of code each. `units` are the places in
  /// `raw`, in order. Blank ones are left out.
  function read(raw, units) {
    const at = new Int32Array(raw.length);
    const texts = [];
    const doc = { raw, at, units: [], byText: new Map(), byStart: new Map(), byEnd: new Map() };
    let length = 0;
    for (const { from, to, ...rest } of units) {
      const start = length;
      for (let i = from; i < to; i++) if (!isSpace(raw.charCodeAt(i))) at[length++] = i;
      if (length === start) continue;
      const text = strip(raw.slice(from, to));
      const index = doc.units.length;
      doc.units.push({ ...rest, from: start, to: length, rawFrom: from, rawTo: to, text });
      texts.push(text);
      push(doc.byText, text, index);
      push(doc.byStart, text.slice(0, CONTEXT), index);
      push(doc.byEnd, text.slice(-CONTEXT), index);
    }
    doc.text = texts.join('');
    doc.at = at.subarray(0, length);
    return doc;
  }

  function unitAt(doc, place) {
    let low = 0, high = doc.units.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (doc.units[middle].from <= place) low = middle;
      else high = middle - 1;
    }
    return low;
  }

  const rawOf = (doc, from, to) => doc.raw.slice(doc.at[from], doc.at[to - 1] + 1);

  // MARK: What a place is known by

  const tail = (doc, index) => doc.units[index]?.text.slice(-CONTEXT) ?? '';
  const head = (doc, index) => doc.units[index]?.text.slice(0, CONTEXT) ?? '';
  /// The first in a sorted list that is not less than `value`.
  function firstFrom(sorted, value, of = (v) => v) {
    let low = 0, high = sorted.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (of(sorted[middle]) < value) low = middle + 1;
      else high = middle;
    }
    return low;
  }

  /// Everywhere that these very units are, in order, and by what is around them. Many notes ask for the same.
  function copiesOf(doc, units) {
    doc.copies ??= new Map();
    const key = units.join('\n');
    let found = doc.copies.get(key);
    if (found) return found;
    found = { all: [], byBefore: new Map(), byAfter: new Map(), byBoth: new Map() };
    for (const index of doc.byText.get(units[0]) ?? []) {
      if (!units.every((text, i) => doc.units[index + i]?.text === text)) continue;
      const before = tail(doc, index - 1), after = head(doc, index + units.length);
      found.all.push(index);
      push(found.byBefore, before, index);
      push(found.byAfter, after, index);
      push(found.byBoth, `${before}\n${after}`, index);
    }
    doc.copies.set(key, found);
    return found;
  }

  /// Everywhere that a unit ending with `before` is followed by one starting with `after`, with neither of them in between.
  /// The start and the end of the document are no neighbours: anything can be added there.
  function pairsOf(doc, before, after) {
    if (!before || !after) return [];
    doc.pairs ??= new Map();
    const key = `${before}\n${after}`;
    let found = doc.pairs.get(key);
    if (found) return found;
    found = [];
    const starts = doc.byEnd.get(before) ?? [], ends = doc.byStart.get(after) ?? [];
    // Only the shorter list is gone through.
    if (starts.length <= ends.length) {
      starts.forEach((p, i) => {
        const q = ends[firstFrom(ends, p + 1)];
        if (q !== undefined && !(starts[i + 1] < q)) found.push([p, q]);
      });
    } else {
      ends.forEach((q, i) => {
        const p = starts[firstFrom(starts, q) - 1];
        if (p !== undefined && !(ends[i - 1] > p)) found.push([p, q]);
      });
    }
    doc.pairs.set(key, found);
    return found;
  }

  /// What is needed to find this place again.
  function capture(doc, from, to) {
    const first = unitAt(doc, from), last = unitAt(doc, to - 1);
    const before = tail(doc, first - 1), after = head(doc, last + 1);
    const copies = copiesOf(doc, doc.units.slice(first, last + 1).map((u) => u.text));
    const pairs = pairsOf(doc, before, after);
    const pair = firstFrom(pairs, first - 1, ([p]) => p);
    const isPair = pairs[pair]?.[0] === first - 1 && pairs[pair][1] === last + 1;
    return {
      quote: rawOf(doc, from, to),
      units: doc.units.slice(first, last + 1).map((u) => doc.raw.slice(u.rawFrom, u.rawTo).trim()),
      offset: from - doc.units[first].from,
      length: to - from,
      before,
      after,
      place: from,
      // Which one it is of those that say the same, and whether its neighbours tell it from the others.
      copy: firstFrom(copies.all, first),
      copies: copies.all.length,
      // How often each of its units is in the document.
      counts: doc.units.slice(first, last + 1).map((u) => doc.byText.get(u.text).length),
      isOwn: copies.byBoth.get(`${before}\n${after}`)?.length === 1,
      // Which one its neighbours are of those that are the same. None if they do not say where it is.
      pair,
      pairs: isPair ? pairs.length : 0,
    };
  }

  // MARK: Finding

  const region = (doc, first, last) => ({ first, last, from: doc.units[first].from, to: doc.units[last].to });

  function nearest(doc, sorted, place) {
    const i = firstFrom(sorted, place, (index) => doc.units[index].from);
    const [a, b] = [sorted[i - 1], sorted[i]];
    if (a === undefined || b === undefined) return a ?? b;
    return place - doc.units[a].from <= doc.units[b].from - place ? a : b;
  }

  /// The very same units: the index of the first, null if they are nowhere, or -1 if some are there and nobody can say whether
  /// they are these or others with the same text.
  function same(doc, anchor, units) {
    const { all, byBefore, byAfter, byBoth } = copiesOf(doc, units);
    if (!all.length) return null;
    const both = byBoth.get(`${anchor.before}\n${anchor.after}`) ?? [];
    const { copy = 0, copies = 1, isOwn = true } = anchor;
    if (isOwn && both.length === 1) return both[0];
    if (all.length === copies) return all[copy];
    if (all.length < copies) return -1;
    const place = anchor.place - anchor.offset;
    if (both.length) return nearest(doc, both, place);
    const near = [byBefore, byAfter].map((map, i) => nearest(doc, map.get(i ? anchor.after : anchor.before) ?? [], place)).filter((i) => i !== undefined);
    return nearest(doc, near.length ? near.sort((a, b) => a - b) : all, place);
  }

  const gramsIn = (text, size) => {
    const all = new Set();
    for (let i = 0; i + size <= text.length; i++) all.add(text.slice(i, i + size));
    return all;
  };

  /// The units with each piece of two or three characters. Only made for a note that nothing else finds.
  function gramsOf(doc, size) {
    doc.byGram ??= new Map();
    let map = doc.byGram.get(size);
    if (map) return map;
    doc.byGram.set(size, map = new Map());
    doc.units.forEach(({ text }, index) => {
      for (let i = 0; i + size <= text.length; i++) {
        const gram = text.slice(i, i + size);
        const all = map.get(gram);
        if (!all) map.set(gram, [index]);
        else if (all[all.length - 1] !== index) all.push(index);
      }
    });
    return map;
  }

  /// How much of the text is in pieces that are in `pieces` too. Any long English text has all the short ones.
  function keptIn(text, pieces, size) {
    let kept = 0, end = 0;
    for (let i = 0; i + size <= text.length; i++) {
      if (!pieces.has(text.slice(i, i + size))) continue;
      kept += i + size - Math.max(end, i);
      end = i + size;
    }
    return kept;
  }
  function keptLength(doc, text, index) {
    const size = Math.min(6, Math.max(3, text.length >> 1));
    const unit = doc.units[index];
    unit.pieces ??= new Map();
    if (!unit.pieces.has(size)) unit.pieces.set(size, gramsIn(unit.text, size));
    return keptIn(text, unit.pieces.get(size), size);
  }

  // MARK: Two versions

  /// What is needed of a version to compare a later one with it.
  const versionOf = (doc) => doc.version ??= { byText: doc.byText, texts: doc.units.map((u) => u.text), raws: doc.units.map((u) => doc.raw.slice(u.rawFrom, u.rawTo)) };

  /// What was changed in one go, between units that are in both versions: `old` is gone since, `next` is new. The gaps before the
  /// first of them and behind the last one count too.
  function gapsSince(doc, version) {
    doc.gaps ??= new Map();
    let gaps = doc.gaps.get(version);
    if (gaps) return gaps;
    // Those that are there once in both, as many as are still in the same order.
    const pairs = [], ends = [], links = [];
    for (const [text, [index, ...more]] of version.byText) {
      const now = doc.byText.get(text);
      if (!more.length && now?.length === 1) pairs.push([index, now[0]]);
    }
    pairs.forEach(([, now], i) => {
      const at = firstFrom(ends, now, (k) => pairs[k][1]);
      links[i] = ends[at - 1];
      ends[at] = i;
    });
    const kept = [[version.texts.length, doc.units.length]];
    for (let i = ends.at(-1); i !== undefined; i = links[i]) kept.unshift(pairs[i]);
    let [a, b] = [-1, -1];
    gaps = kept.map(([p, q]) => {
      const gap = { from: a + 1, to: p, start: b + 1, stop: q, isBetween: a >= 0 && p < version.texts.length, heirs: null };
      [a, b] = [p, q];
      return gap;
    });
    doc.gaps.set(version, gaps);
    return gaps;
  }

  /// The words of a text, and Chinese in pairs of two characters. Without marks, and without the small words that are everywhere.
  function wordsOf(text) {
    const found = [];
    for (const [run] of text.matchAll(/[A-Za-z0-9_\u00C0-\u024F\u0370-\u052F]+|[^\sA-Za-z0-9_\u00C0-\u024F\u0370-\u052F\p{P}\p{S}]+/gu)) {
      if (/^[A-Za-z0-9_\u00C0-\u024F\u0370-\u052F]/.test(run)) {
        if (run.length > 3 || /\d/.test(run)) found.push([run.toLowerCase(), run.length]);
      } else {
        const letters = [...run];
        letters.forEach((c, i) => found.push([c, 1, letters[i - 1] + c, c + letters[i + 1]]));
        if (letters.length === 1) found.at(-1)[2] = found.at(-1)[3] = `${run} `;
      }
    }
    const pieces = new Set(found.flatMap(([word, , before, after]) => before ? [before, after] : [word]));
    return { found, pieces, length: found.reduce((sum, [, length]) => sum + length, 0) };
  }
  /// How many letters of `a` are in words that are in `b` too.
  const shared = (a, b) => a.found.reduce((sum, [word, length, before, after]) => sum + ((before ? b.pieces.has(before) || b.pieces.has(after) : b.pieces.has(word)) ? length : 0), 0);

  /// For each unit that is new in this gap the one that it was made from: the one that most of its words are from, and that has
  /// most of its own words in there. By the index in the old version, with the share of that one that is still there. The index
  /// is null if it could be more than one.
  function heirsIn(doc, version, gap) {
    if (gap.heirs) return gap.heirs;
    const heirs = gap.heirs = new Map();
    const old = [], next = [];
    for (let i = gap.from; i < gap.to; i++) if ((doc.byText.get(version.texts[i])?.length ?? 0) < version.byText.get(version.texts[i]).length) old.push(i);
    for (let i = gap.start; i < gap.stop; i++) if (!version.byText.has(doc.units[i].text)) next.push(i);
    const size = old.reduce((sum, i) => sum + version.texts[i].length, 0) * next.length + next.reduce((sum, i) => sum + doc.units[i].text.length, 0) * old.length;
    // Then it is another document.
    if (size > 2_000_000) return heirs;
    const words = old.map((i) => wordsOf(version.raws[i]));
    next.forEach((index, n) => {
      const own = wordsOf(rawOf(doc, doc.units[index].from, doc.units[index].to));
      const scores = words.map((word) => shared(own, word)), shares = words.map((word) => shared(word, own) / (word.length || 1));
      const most = Math.max(...scores), best = Math.max(...shares);
      if (!(most > 0)) return;
      let from = scores.indexOf(most);
      if (scores.lastIndexOf(most) !== from || shares[from] < best) {
        // Then the order has to say it.
        if (old.length !== next.length || (scores[n] < most && shares[n] < best)) {
          heirs.set(index, { from: null, share: 0 });
          return;
        }
        from = n;
      }
      const share = shares[from];
      const isInPlace = gap.isBetween && old.length === next.length && from === n;
      if (share >= (isInPlace ? 0.2 : 0.5)) heirs.set(index, { from: old[from], share });
    });
    return heirs;
  }

  const gapAt = (gaps, key, index) => gaps[firstFrom(gaps, index, (gap) => gap[key])];
  /// Whether the unit at `index` was made from another one than these, or may have been.
  function isFromOther(doc, version, index, units) {
    const heir = heirsIn(doc, version, gapAt(gapsSince(doc, version), 'stop', index)).get(index);
    return heir ? !units.includes(version.texts[heir.from]) : false;
  }

  /// Where the units were in that version: the index of the first, or null if that is not clear.
  function indexIn(version, anchor, units) {
    const all = (version.byText.get(units[0]) ?? []).filter((index) => units.every((text, i) => version.texts[index + i] === text));
    return all.length === (anchor.copies ?? 1) ? all[anchor.copy ?? 0] : all.length === 1 ? all[0] : null;
  }

  /// What has become of these units right where they were, however much longer it is.
  function grown(doc, version, anchor, units) {
    const index = indexIn(version, anchor, units);
    if (index === null) return null;
    const gaps = gapsSince(doc, version);
    let first = Infinity, last = -1, isNew = false;
    units.forEach((text, i) => {
      const gap = gapAt(gaps, 'to', index + i);
      let now;
      if (gap.to === index + i) now = gap.stop;
      else {
        // One like it that is still there could be this one.
        for (let k = gap.start; k < gap.stop; k++) if (doc.units[k].text === text) return;
        const [best] = [...heirsIn(doc, version, gap)].filter(([, { from }]) => from === index + i).sort(([, a], [, b]) => b.share - a.share);
        if (!best) return;
        [now] = best;
        isNew = true;
      }
      first = Math.min(first, now);
      last = Math.max(last, now);
    });
    return isNew && last - first < 2 * units.length + 8 ? region(doc, first, last) : null;
  }

  // MARK: Without its neighbours

  /// The unit that this text has become: with most of it, and not much longer than it. `isOther` says which ones are something
  /// else for sure.
  function similar(doc, text, place, share, isOther) {
    if (text.length < 4) return null;
    const size = text.length < 6 ? 2 : 3;
    const map = gramsOf(doc, size);
    // Those that are everywhere say little and take the most time.
    const rare = [...gramsIn(text, size)].map((gram) => map.get(gram)).filter(Boolean).sort((a, b) => a.length - b.length).slice(0, 32);
    const counts = new Map();
    for (const all of rare) if (all.length < 400) for (const index of all) counts.set(index, (counts.get(index) ?? 0) + 1);
    const distance = (index) => Math.abs(doc.units[index].from - place);
    return [...counts].filter(([index]) => !isOther(index)).sort(([a, m], [b, n]) => n - m || distance(a) - distance(b)).slice(0, 5)
      .filter(([, count], _, [[, most]]) => count * 2 >= most)
      .map(([index]) => ({ index, kept: keptLength(doc, text, index) }))
      .filter(({ index, kept }) => kept >= text.length * share && kept * 3 >= doc.units[index].text.length)
      .reduce((best, next) => (!best || next.kept > best.kept ? next : best), null);
  }

  /// The place with most of these units, whatever is around it.
  function alike(doc, anchor, units, known) {
    const total = units.reduce((sum, text) => sum + text.length, 0);
    const isOther = (index) => {
      const { text } = doc.units[index];
      if (tail(doc, index) === anchor.before || head(doc, index) === anchor.after || known?.byText.has(text)) return true;
      return known ? isFromOther(doc, known, index, units) : false;
    };
    let first = Infinity, last = -1, kept = 0, place = anchor.place - anchor.offset;
    for (const text of units) {
      const exact = text.length >= 8 && doc.byText.get(text);
      // Without the version before, one that only looks like it can have been there all the time.
      const index = exact ? nearest(doc, exact, place) : similar(doc, text, place, known ? 0.5 : 0.75, isOther)?.index;
      if (index !== undefined) {
        kept += text.length;
        first = Math.min(first, index);
        last = Math.max(last, index);
      }
      place += text.length;
    }
    return kept * 2 >= total && last - first < 2 * units.length + 8 ? region(doc, first, last) : null;
  }

  /// All of the units are still there, each for itself, only with something new between them.
  function spread(doc, anchor, units, found) {
    let index = found.first, first = null, last = null;
    for (const text of units) {
      while (index <= found.last && doc.units[index].text !== text) index++;
      if (index > found.last) return null;
      last = index++;
      first ??= last;
    }
    const lead = units.slice(0, -1).reduce((sum, text) => sum + text.length, 0);
    return { from: doc.units[first].from + anchor.offset, to: doc.units[last].from + anchor.offset + anchor.length - lead };
  }

  /// `kind` is "same", "changed" or "gone". Better gone than somewhere else: "same" and "changed" need a reason.
  /// `before` is the version where the note was seen last, as from `versionOf`, if that is known. Without it, one that
  /// was lost already is only found by its very text: what looks like it now did so then.
  function locate(doc, anchor, before, wasLost = false) {
    const units = anchor.units.map(strip);
    const index = same(doc, anchor, units);
    if (index !== null && index !== -1) {
      const from = doc.units[index].from + anchor.offset;
      return { kind: 'same', from, to: from + anchor.length };
    }
    // It says something only if the note was right there then.
    const known = before && units.every((text) => before.byText.has(text)) ? before : null;
    if (wasLost && !known) return { kind: 'gone' };
    const { pair = 0, pairs = 1, isOwn = true, counts = [] } = anchor;
    // The same text is still somewhere. Only a place that there was once, and still is, says that it is not this one.
    const isUnclear = index === -1;
    const all = pairsOf(doc, anchor.before, anchor.after);
    let found = null;
    if (pairs && all.length === pairs && (!isUnclear || (isOwn && pairs === 1))) {
      const [p, q] = all[pair];
      const inside = doc.units.slice(p + 1, q);
      // The neighbours have come together, or something else from the document is between them.
      if (inside.every(({ text }) => known?.byText.has(text) && !units.includes(text))) return { kind: 'gone' };
      if (inside.length <= units.length + 8) found = region(doc, p + 1, q - 1);
    }
    if (known) found ??= grown(doc, known, anchor, units);
    if (!isUnclear) found ??= alike(doc, anchor, units, known);
    if (!found) return { kind: 'gone' };
    const place = spread(doc, anchor, units, found);
    if (place) return { kind: 'same', ...place };
    // Each of them is still in the document, word for word and as often as before, only not together. That is no answer to the
    // note.
    return units.every((text, i) => (doc.byText.get(text)?.length ?? 0) >= (counts[i] ?? 1)) ? { kind: 'gone' } : { kind: 'changed', ...found };
  }

  /// The quoted text itself, in this part of the document.
  function quoted(doc, anchor, within) {
    const quote = strip(anchor.quote);
    const text = doc.text.slice(within.from, within.to);
    let best = null;
    for (let i = text.indexOf(quote); i >= 0; i = text.indexOf(quote, i + 1)) {
      if (best === null || Math.abs(i - anchor.offset) < Math.abs(best - anchor.offset)) best = i;
    }
    return best === null ? null : { from: within.from + best, to: within.from + best + quote.length };
  }

  // MARK: What is new

  const tokens = (text) => text.match(/[A-Za-z0-9_\u00C0-\u024F\u0370-\u052F]+|[^\s]/gu) ?? [];

  /// The places in `next`, a region of the document, that are not in the old units.
  function changes(doc, old, next) {
    doc.changes ??= new Map();
    const key = `${next.from} ${next.to}\n${old.join('\n')}`;
    let found = doc.changes.get(key);
    if (!found) doc.changes.set(key, found = compare(doc, old, next));
    return found;
  }
  function compare(doc, old, next) {
    const a = tokens(old.join('\n'));
    const b = tokens(rawOf(doc, next.from, next.to));
    let start = 0;
    while (start < a.length && start < b.length && a[start] === b[start]) start++;
    let end = 0;
    while (end < a.length - start && end < b.length - start && a[a.length - 1 - end] === b[b.length - 1 - end]) end++;
    const isKept = b.map((_, i) => i < start || i >= b.length - end);
    const m = a.length - start - end, n = b.length - start - end;
    if (m && n && m * n > 250_000) {
      // Too much for that. What is in longer pieces of the old text is not new.
      const size = 8;
      const pieces = gramsIn(a.slice(start, a.length - end).join(''), size);
      const text = b.slice(start, b.length - end).join('');
      const isOld = new Uint8Array(text.length);
      for (let i = 0; i + size <= text.length; i++) if (pieces.has(text.slice(i, i + size))) isOld.fill(1, i, i + size);
      for (let j = start, at = 0; j < b.length - end; at += b[j++].length) isKept[j] = isOld[at] === 1 && isOld[at + b[j].length - 1] === 1;
    } else if (m && n) {
      const width = n + 1;
      const lengths = new Uint16Array((m + 1) * width);
      for (let i = m - 1; i >= 0; i--) {
        for (let j = n - 1; j >= 0; j--) {
          const at = i * width + j;
          lengths[at] = a[start + i] === b[start + j] ? lengths[at + width + 1] + 1 : Math.max(lengths[at + width], lengths[at + 1]);
        }
      }
      for (let i = 0, j = 0; i < m && j < n;) {
        const at = i * width + j;
        if (a[start + i] === b[start + j]) { isKept[start + j] = true; i++; j++; }
        else if (lengths[at + width] >= lengths[at + 1]) i++;
        else j++;
      }
    }
    // Two or three letters that happen to be the same do not break up what is new.
    for (let i = start; i < b.length - end;) {
      let j = i;
      while (j < b.length - end && isKept[j] === isKept[i]) j++;
      if (isKept[i] && i > start && j < b.length - end && b.slice(i, j).join('').length < 4) isKept.fill(false, i, j);
      i = j;
    }
    const isWord = (token) => /[\p{L}\p{N}]/u.test(token);
    const found = [];
    let place = next.from;
    for (let i = 0; i < b.length;) {
      let j = i, length = 0;
      while (j < b.length && isKept[j] === isKept[i]) length += b[j++].length;
      if (!isKept[i]) {
        let [first, last, from, to] = [i, j - 1, place, place + length];
        while (first <= last && !isWord(b[first])) from += b[first++].length;
        while (last >= first && !isWord(b[last])) to -= b[last--].length;
        if (from < to) found.push({ from, to });
      }
      place += length;
      i = j;
    }
    return found;
  }

  // MARK: Notes

  /// Where the note is in this version of the document, and what has become of it. What it returns replaces what the note had.
  ///
  /// `phase`: "draft" is not sent, and nothing but the user ends it. "pending" may be sent, so what it was made from has to
  /// stay. "sent" is done once its text has changed. A done one is open again if the old text comes back.
  function follow(doc, note, before = null) {
    const { phase, anchor } = note;
    const at = ({ from, to }, more) => ({ phase, isLost: false, anchor, now: null, from, to, changes: [], ...more });
    const lost = { phase, isLost: phase !== 'done', anchor, now: note.now ?? null, from: null, to: null, changes: [] };
    if (!doc.units.length) return lost;

    if (phase === 'done') {
      // As long as the old text is there, nothing is done. Unless it is another one with the same text.
      const units = anchor.units.map(strip);
      const old = same(doc, anchor, units);
      const [own, ...others] = anchor.isOwn && anchor.copies > 1 && anchor.pairs === 1 ? pairsOf(doc, anchor.before, anchor.after) : [];
      const isOther = own && !others.length && own[1] - own[0] > 1 && !spread(doc, anchor, units, { first: own[0] + 1, last: own[1] - 1 });
      if (old !== null && old !== -1 && !isOther) {
        const from = doc.units[old].from + anchor.offset;
        return at({ from, to: from + anchor.length }, { phase: 'sent' });
      }
      const next = note.now ? locate(doc, note.now, before) : { kind: 'gone' };
      return next.kind === 'gone' ? lost : at(next, { now: capture(doc, next.from, next.to), changes: changes(doc, anchor.units, next) });
    }

    const found = locate(doc, anchor, before, note.isLost);
    if (found.kind === 'changed' && phase === 'sent') {
      return at(found, { phase: 'done', now: capture(doc, found.from, found.to), changes: changes(doc, anchor.units, found) });
    }
    // A note that is not sent stays with its words.
    const place = found.kind === 'same' ? found : found.kind === 'changed' ? quoted(doc, anchor, found) : null;
    if (!place) return lost;
    return at(place, phase === 'pending' ? {} : { anchor: capture(doc, place.from, place.to) });
  }

  return { read, versionOf, capture, locate, follow, unitAt, rawOf, strip };
})();
