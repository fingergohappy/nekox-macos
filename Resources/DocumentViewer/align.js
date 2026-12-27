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

  /// What is needed to find this place again.
  function capture(doc, from, to) {
    const first = unitAt(doc, from), last = unitAt(doc, to - 1);
    return {
      quote: rawOf(doc, from, to),
      units: doc.units.slice(first, last + 1).map((u) => doc.raw.slice(u.rawFrom, u.rawTo).trim()),
      offset: from - doc.units[first].from,
      length: to - from,
      before: doc.units[first - 1]?.text.slice(-CONTEXT) ?? '',
      after: doc.units[last + 1]?.text.slice(0, CONTEXT) ?? '',
      place: from,
    };
  }

  // MARK: Finding

  const endsBefore = (doc, index, text) => (text ? index > 0 && doc.units[index - 1].text.endsWith(text) : index === 0);
  const startsAt = (doc, index, text) => (text ? index < doc.units.length && doc.units[index].text.startsWith(text) : index === doc.units.length);
  const region = (doc, first, last) => ({ first, last, from: doc.units[first].from, to: doc.units[last].to });

  /// The very same units. `score` counts the neighbours that are still the same too.
  function same(doc, anchor, units) {
    let best = null;
    for (const index of doc.byText.get(units[0]) ?? []) {
      if (!units.every((text, i) => doc.units[index + i]?.text === text)) continue;
      const score = Number(endsBefore(doc, index, anchor.before)) + Number(startsAt(doc, index + units.length, anchor.after));
      const distance = Math.abs(doc.units[index].from + anchor.offset - anchor.place);
      if (!best || score > best.score || (score === best.score && distance < best.distance)) {
        best = { ...region(doc, index, index + units.length - 1), score, distance };
      }
    }
    return best;
  }

  /// What is between the same neighbours now. `empty` if they are next to each other.
  function between(doc, anchor, count) {
    const starts = anchor.before ? doc.byEnd.get(anchor.before) ?? [] : [-1];
    const ends = anchor.after ? doc.byStart.get(anchor.after) ?? [] : [doc.units.length];
    let best = null;
    for (const p of starts) {
      const q = ends.find((q) => q > p);
      if (q === undefined || q - p - 1 > count + 8) continue;
      const distance = Math.abs((doc.units[p]?.to ?? 0) + anchor.offset - anchor.place);
      if (!best || distance < best.distance) best = { p, q, distance };
    }
    if (!best) return null;
    return best.q === best.p + 1 ? { empty: true } : region(doc, best.p + 1, best.q - 1);
  }

  const grams = (text) => {
    const size = text.length < 6 ? 2 : 3;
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

  /// The unit that has most of this text, if that is at least half of it.
  function similar(doc, text, place) {
    if (text.length < 4) return null;
    const own = [...grams(text)];
    const map = gramsOf(doc, own[0].length);
    // Those that are everywhere say little and take the most time.
    const rare = own.map((gram) => map.get(gram)).filter(Boolean).sort((a, b) => a.length - b.length).slice(0, 32);
    const counts = new Map();
    for (const all of rare) if (all.length < 400) for (const index of all) counts.set(index, (counts.get(index) ?? 0) + 1);
    const distance = (index) => Math.abs(doc.units[index].from - place);
    return [...counts].sort(([a, m], [b, n]) => n - m || distance(a) - distance(b)).slice(0, 5)
      .map(([index]) => ({ index, kept: keptLength(text, doc.units[index].text) }))
      .filter(({ kept }) => kept >= text.length / 2)
      .reduce((best, next) => (!best || next.kept > best.kept ? next : best), null);
  }

  /// How much of the text is still there, in pieces of some length. Any long English text has all the short ones.
  function keptLength(old, next) {
    const least = Math.min(6, Math.max(3, old.length >> 1));
    let kept = 0;
    for (let i = 0; i + least <= old.length;) {
      let size = least;
      if (!next.includes(old.slice(i, i + size))) { i++; continue; }
      while (i + size < old.length && next.includes(old.slice(i, i + size + 1))) size++;
      kept += size;
      i += size;
    }
    return kept;
  }

  /// The place with most of these units, whatever is around it.
  function alike(doc, anchor, units) {
    const total = units.reduce((sum, text) => sum + text.length, 0);
    let first = Infinity, last = -1, kept = 0, place = anchor.place - anchor.offset;
    for (const text of units) {
      const exact = text.length >= 8 && doc.byText.get(text);
      const index = exact
        ? exact.reduce((a, b) => (Math.abs(doc.units[b].from - place) < Math.abs(doc.units[a].from - place) ? b : a))
        : similar(doc, text, place)?.index;
      if (index !== undefined) {
        kept += text.length;
        first = Math.min(first, index);
        last = Math.max(last, index);
      }
      place += text.length;
    }
    return kept * 2 >= total && last - first < 2 * units.length + 8 ? region(doc, first, last) : null;
  }

  /// `kind` is "same", "changed" or "gone".
  function locate(doc, anchor) {
    const units = anchor.units.map(strip);
    const exact = same(doc, anchor, units);
    if (exact?.score > 0) return { kind: 'same', ...exact };
    const inside = between(doc, anchor, units.length);
    // Another one can say the same, and this one be changed.
    if (inside && !inside.empty && !(exact && exact.first >= inside.first && exact.last <= inside.last)) return { kind: 'changed', ...inside };
    if (exact) return { kind: 'same', ...exact };
    const other = alike(doc, anchor, units);
    return other ? { kind: 'changed', ...other } : { kind: 'gone' };
  }

  /// The quoted text itself, in this part of the document or in all of it.
  function quoted(doc, anchor, within) {
    const quote = strip(anchor.quote);
    const [from, to] = within ? [within.from, within.to] : [0, doc.text.length];
    const wanted = within ? within.from + anchor.offset : anchor.place;
    let best = null, count = 0;
    for (let i = doc.text.indexOf(quote, from); i >= 0 && i + quote.length <= to; i = doc.text.indexOf(quote, i + 1)) {
      count++;
      if (best === null || Math.abs(i - wanted) < Math.abs(best - wanted)) best = i;
    }
    // A short word that is all over the document says nothing.
    if (best === null || (!within && (quote.length < 4 || (quote.length < 12 && count > 1)))) return null;
    return { from: best, to: best + quote.length };
  }

  // MARK: What is new

  const tokens = (text) => text.match(/[A-Za-z0-9_\u00C0-\u024F\u0370-\u052F]+|[^\s]/gu) ?? [];

  /// The places in `next`, a region of the document, that are not in the old units.
  function changes(doc, old, next) {
    const a = tokens(old.join('\n'));
    const b = tokens(rawOf(doc, next.from, next.to));
    let start = 0;
    while (start < a.length && start < b.length && a[start] === b[start]) start++;
    let end = 0;
    while (end < a.length - start && end < b.length - start && a[a.length - 1 - end] === b[b.length - 1 - end]) end++;
    const isKept = b.map((_, i) => i < start || i >= b.length - end);
    const m = a.length - start - end, n = b.length - start - end;
    if (m && n && m * n <= 4_000_000) {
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

  const moved = (anchor, found) => ({ from: found.from + anchor.offset, to: found.from + anchor.offset + anchor.length });

  /// Where the note is in this version of the document, and what has become of it. What it returns replaces what the note had.
  ///
  /// `phase`: "draft" is not sent, and nothing but the user ends it. "pending" may be sent, so what it was made from has to
  /// stay. "sent" is done once its text has changed. A done one is open again if the old text comes back.
  function follow(doc, note) {
    const { phase, anchor } = note;
    const at = ({ from, to }, more) => ({ phase, isLost: false, anchor, now: null, from, to, changes: [], ...more });
    const lost = { phase, isLost: true, anchor, now: null, from: null, to: null, changes: [] };
    if (!doc.units.length) return { ...lost, phase, isLost: phase !== 'done', now: note.now ?? null };

    if (phase === 'done') {
      const now = note.now;
      const done = (found) => at(found, { now: capture(doc, found.from, found.to), changes: changes(doc, anchor.units, found) });
      const still = now && same(doc, now, now.units.map(strip));
      if (still) return done(still);
      const old = same(doc, anchor, anchor.units.map(strip));
      if (old && old.score > 0) return at(moved(anchor, old), { phase: 'sent' });
      const next = now && locate(doc, now);
      return next && next.kind !== 'gone' ? done(next) : { ...lost, isLost: false, now };
    }

    const found = locate(doc, anchor);
    if (found.kind === 'same') {
      const place = moved(anchor, found);
      return at(place, phase === 'pending' ? {} : { anchor: capture(doc, place.from, place.to) });
    }
    if (found.kind === 'changed' && phase === 'sent') {
      return at(found, { phase: 'done', now: capture(doc, found.from, found.to), changes: changes(doc, anchor.units, found) });
    }
    const place = (found.kind === 'changed' && quoted(doc, anchor, found)) || quoted(doc, anchor);
    if (!place) return lost;
    return at(place, phase === 'pending' ? {} : { anchor: capture(doc, place.from, place.to) });
  }

  return { read, capture, follow, unitAt, rawOf, strip };
})();
