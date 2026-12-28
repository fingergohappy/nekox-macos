// Editing the source of a document, with the keys of Vim. Loaded with the first document that is edited, after viewer.js
// and in the same world.
globalThis.nekox.editor = (() => {
  'use strict';

  const {
    Compartment, EditorState, EditorView, HighlightStyle, Prec, Text, Vim, bracketMatching, defaultKeymap,
    deleteMarkupBackward, drawSelection, getCM, highlightActiveLine, highlightSpecialChars, history, historyKeymap,
    indentWithTab, insertNewlineContinueMarkup, keymap, lineNumbers, markdownLanguage, scrollPastEnd,
    syntaxHighlighting, tags, unifiedMergeView, vim,
  } = CodeMirrorKit;
  const { inside } = nekox;
  const { post, docs } = inside;
  const host = document.getElementById('nekox-editor');
  const edits = new Map();
  let shown = null;
  let labels = {};
  /// Ends when the document that was left last has everything that is drawn in it.
  let drawing = null;

  // MARK: Text as it is in the file

  /// The editor counts in "\n". A file that uses "\r\n" throughout gets it back. In one that mixes both, the "\r" stay in the
  /// text and can be seen, as in Vim.
  function read(raw) {
    const mark = raw.startsWith('\uFEFF') ? '\uFEFF' : '';
    const text = raw.slice(mark.length);
    const isDos = text.includes('\r\n') && !/(^|[^\r])\n/.test(text) && !/\r(?!\n)/.test(text);
    return { mark, end: isDos ? '\r\n' : '\n', doc: Text.of((isDos ? text.replaceAll('\r\n', '\n') : text).split('\n')) };
  }
  const write = (edit, doc = edit.view.state.doc) => edit.mark + doc.sliceString(0, doc.length, edit.end);

  // MARK: Look

  const look = EditorView.theme({
    '&': { height: '100%', color: 'var(--text)', backgroundColor: 'var(--bg)', fontSize: '13px' },
    '&.cm-focused': { outline: 'none' },
    '.cm-scroller': { fontFamily: 'var(--mono)', lineHeight: '1.62' },
    '.cm-content': { padding: '14px 0', caretColor: 'var(--accent)' },
    '.cm-line': { padding: '0 18px 0 10px' },
    '.cm-gutters': { backgroundColor: 'var(--bg)', color: 'var(--muted)', border: 'none', paddingLeft: '8px' },
    '.cm-activeLineGutter': { backgroundColor: 'transparent', color: 'var(--secondary)' },
    '.cm-activeLine': { backgroundColor: 'color-mix(in srgb, var(--elevated) 45%, transparent)' },
    '.cm-cursor': { borderLeft: '2px solid var(--accent)' },
    '.cm-selectionLayer .cm-selectionBackground, &.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground': { background: 'var(--selection)' },
    '.cm-fat-cursor': { background: 'var(--accent) !important', color: 'var(--bg) !important' },
    '&:not(.cm-focused) .cm-fat-cursor': { background: 'none !important', outline: '1px solid var(--accent) !important', color: 'transparent !important' },
    '.cm-searchMatch': { backgroundColor: 'color-mix(in srgb, var(--waiting) 38%, transparent) !important' },
    '.cm-panels': { backgroundColor: 'var(--elevated)', color: 'var(--secondary)', borderTop: '1px solid var(--border) !important' },
    '.cm-vim-panel': { fontFamily: 'var(--mono)', fontSize: '12px', padding: '4px 12px', minHeight: '26px', alignItems: 'center' },
    '.cm-vim-panel input': { font: 'inherit', color: 'var(--text)' },
    '.cm-vim-panel .error': { color: 'var(--danger)' },
    '.cm-specialChar': { color: 'var(--danger)' },
    '.cm-changedLine': { backgroundColor: 'color-mix(in srgb, var(--done) 14%, transparent) !important' },
    '.cm-changedText': { background: 'color-mix(in srgb, var(--done) 30%, transparent) !important' },
    '.cm-deletedChunk': { backgroundColor: 'color-mix(in srgb, var(--danger) 12%, transparent) !important', paddingLeft: '10px' },
    '.cm-deletedChunk .cm-deletedText': { background: 'color-mix(in srgb, var(--danger) 30%, transparent) !important' },
    '.cm-changeGutter': { width: '3px', paddingLeft: '0' },
    '.cm-chunkButtons': { insetInlineEnd: '10px' },
    '.cm-chunkButtons button': {
      font: '600 12px -apple-system, sans-serif', color: 'var(--text)', background: 'var(--elevated)', cursor: 'default',
      border: '1px solid var(--border)', borderRadius: '5px', margin: '2px 0 0 4px', width: '26px', height: '20px', padding: '0',
    },
  });
  const colors = syntaxHighlighting(HighlightStyle.define([
    { tag: tags.heading, fontWeight: '650', color: 'var(--c-magenta)' },
    { tag: tags.strong, fontWeight: '650' },
    { tag: tags.emphasis, fontStyle: 'italic' },
    { tag: tags.strikethrough, textDecoration: 'line-through' },
    { tag: [tags.link, tags.url], color: 'var(--c-blue)' },
    { tag: tags.monospace, color: 'var(--c-green)' },
    { tag: tags.quote, color: 'var(--secondary)' },
    { tag: tags.labelName, color: 'var(--c-cyan)' },
    { tag: [tags.processingInstruction, tags.contentSeparator, tags.comment], color: 'var(--muted)' },
    { tag: [tags.escape, tags.character], color: 'var(--c-yellow)' },
  ]));
  const keys = Prec.high(keymap.of([
    { key: 'Enter', run: insertNewlineContinueMarkup },
    { key: 'Backspace', run: deleteMarkupBackward },
    ...defaultKeymap, ...historyKeymap, indentWithTab,
  ]));

  // MARK: Commands of Vim

  const editOf = (cm) => [...edits.values()].find((e) => e.view === cm.cm6);
  const command = (name) => (cm, params) => {
    const edit = editOf(cm);
    if (!edit) return;
    const rest = (params?.argString ?? '').trim();
    if (rest && rest !== '!') return notice(edit, labels.onlyHere, true);
    post({ command: name, id: edit.id, force: rest === '!' });
  };
  Vim.defineEx('write', 'w', command('save'));
  Vim.defineEx('wq', 'wq', command('saveAndLeave'));
  Vim.defineEx('xit', 'x', command('saveAndLeave'));
  Vim.defineEx('quit', 'q', command('leave'));
  Vim.defineEx('edit', 'e', command('reload'));
  Vim.defineEx('tabnext', 'tabn', command('nextTab'));
  Vim.defineEx('tabprevious', 'tabp', command('previousTab'));
  Vim.map('ZZ', ':wq<CR>', 'normal');
  Vim.map('ZQ', ':q!<CR>', 'normal');
  Vim.map('gt', ':tabnext<CR>', 'normal');
  Vim.map('gT', ':tabprevious<CR>', 'normal');

  function notice(edit, text, isError) {
    const line = document.createElement('span');
    line.textContent = text;
    if (isError) line.className = 'error';
    getCM(edit.view)?.openNotification(line, { bottom: true, duration: isError ? 6000 : 1500 });
  }

  // MARK: State

  const isDirty = (edit) => !edit.view.state.doc.eq(edit.saved);
  function report(edit) {
    const dirty = isDirty(edit);
    if (dirty === edit.wasDirty) return;
    edit.wasDirty = dirty;
    post({ dirty, id: edit.id });
  }
  /// The app keeps what is not saved, in case the web process or the app itself ends.
  function keepDraft(edit) {
    clearTimeout(edit.draftTimer);
    edit.draftTimer = setTimeout(() => {
      if (edits.get(edit.id) === edit && isDirty(edit)) post({ draft: write(edit), id: edit.id });
    }, 400);
  }

  const isSplit = () => document.body.classList.contains('split') && innerWidth >= 760;
  const isPreviewed = (edit) => edit === shown && isSplit();
  function preview(edit, isNow = false) {
    clearTimeout(edit.previewTimer);
    if (!isPreviewed(edit)) return;
    const render = async () => {
      if (!isPreviewed(edit)) return;
      const start = performance.now();
      const needs = await nekox.show(edit.id, edit.view.state.doc.toString());
      edit.renderTime = performance.now() - start;
      if (needs.length) post({ needs });
      follow(edit);
    };
    if (isNow) render();
    // A long document takes its time, and typing comes first.
    else edit.previewTimer = setTimeout(render, Math.max(120, 3 * (edit.renderTime ?? 0)));
  }
  /// The preview shows what the editor has at its top.
  function follow(edit) {
    if (!isPreviewed(edit)) return;
    const { view } = edit;
    const top = view.scrollDOM.scrollTop;
    const block = view.lineBlockAtHeight(Math.max(top - view.documentPadding.top, 0));
    const share = block.height ? Math.min(Math.max((top - view.documentPadding.top - block.top) / block.height, 0), 1) : 0;
    inside.scrollToLine(view.state.doc.lineAt(block.from).number - 1 + share);
  }

  /// What the page has of the document is the text of the file, unless there is an editor.
  function open(id, draft = null) {
    if (edits.has(id) || typeof docs.get(id)?.text !== 'string') return false;
    const file = read(docs.get(id).text);
    const text = draft === null ? file : read(draft);
    const caret = nekox.caret.line(docs.get(id));
    const line = Math.min(caret?.line ?? Math.floor(inside.current?.id === id ? inside.lineAtTop() : 0) + 1, text.doc.lines);
    const edit = { id, ...text, start: { line, text: docs.get(id).text }, saved: file.doc, pending: null, merge: new Compartment(), wasDirty: null, view: null };
    edit.view = new EditorView({
      state: EditorState.create({
        doc: text.doc,
        selection: { anchor: text.doc.line(line).from },
        extensions: [
          vim({ status: true }),
          EditorState.lineSeparator.of('\n'),
          EditorState.tabSize.of(4),
          EditorView.lineWrapping,
          EditorView.contentAttributes.of({ spellcheck: 'false', autocorrect: 'off', autocapitalize: 'off', writingsuggestions: 'false' }),
          lineNumbers(), highlightActiveLine(), highlightSpecialChars({ addSpecialChars: /\r/g }), drawSelection(), history(), bracketMatching(),
          scrollPastEnd(), markdownLanguage, colors, look, keys, edit.merge.of([]),
          EditorView.updateListener.of((update) => {
            if (!update.docChanged) return;
            report(edit);
            keepDraft(edit);
            preview(edit);
          }),
        ],
      }),
    });
    edits.set(id, edit);
    const cm = getCM(edit.view);
    // The app changes the input method with it.
    const tell = () => post({ mode: cm.state.dialog?.querySelector('input') ? 'command' : cm.state.vim?.insertMode ? 'insert' : 'normal', id });
    cm.on('vim-mode-change', tell);
    cm.on('dialog', tell);
    edit.tell = tell;
    edit.view.scrollDOM.addEventListener('scroll', () => follow(edit), { passive: true });
    if (inside.current?.id === id) mount(id);
    // As high in the window as the paragraph was.
    const place = text.doc.line(line).from;
    const bring = (yMargin) => edit.view.dispatch({ effects: EditorView.scrollIntoView(place, { y: 'start', yMargin }) });
    bring(Math.min(Math.max(caret?.y ?? 0, 14), innerHeight * 0.7));
    // In a long document the editor only guesses how high the lines above are.
    const top = shown === edit ? edit.view.coordsAtPos(place)?.top ?? -1 : 14;
    if (top < 0 || top > innerHeight * 0.85) bring(14);
    report(edit);
    return true;
  }

  function mount(id) {
    const edit = edits.get(id) ?? null;
    if (shown === edit) return;
    if (shown) {
      shown.place = shown.view.scrollSnapshot();
      shown.view.dom.remove();
    }
    shown = edit;
    document.body.classList.toggle('editing', !!edit);
    if (!edit) return;
    host.append(edit.view.dom);
    edit.view.requestMeasure();
    if (edit.place) edit.view.dispatch({ effects: edit.place });
    edit.view.focus();
    edit.tell();
    preview(edit, true);
  }
  inside.onShow = mount;
  if (inside.current) mount(inside.current.id);

  /// Back to reading. What is not saved would be gone, so without `discards` the editor stays then. Returns whether it left.
  function leave(id, discards = false) {
    const edit = edits.get(id);
    if (!edit) return true;
    if (!discards && isDirty(edit)) return false;
    const { head } = edit.view.state.selection.main;
    const line = edit.view.state.doc.lineAt(head).number, y = edit.view.coordsAtPos(head)?.top;
    const text = write(edit, edit.saved);
    const isBehind = inside.current?.id !== id;
    drop(id);
    // The user has gone on to another document, and that one stays in front.
    if (isBehind) {
      nekox.update(id, text);
      nekox.caret.toLine(docs.get(id), line);
      return true;
    }
    // The document is there at once. What is drawn in it comes later, and leaves the caret where it is.
    drawing = nekox.show(id, text).then((needs) => { if (needs.length) post({ needs }); });
    // Without a change the user is still where they came from.
    nekox.caret.toLine(docs.get(id), line, y, line === edit.start.line && text === edit.start.text);
    return true;
  }
  function drop(id) {
    const edit = edits.get(id);
    if (!edit) return;
    clearTimeout(edit.previewTimer);
    clearTimeout(edit.draftTimer);
    edits.delete(id);
    if (shown === edit) mount(null);
    edit.view.destroy();
  }

  // MARK: Files

  /// The text for the file. `saved` says when it is there.
  function take(id) {
    const edit = edits.get(id);
    if (!edit) return null;
    edit.pending = edit.view.state.doc;
    return write(edit);
  }
  function saved(id) {
    const edit = edits.get(id);
    if (!edit) return;
    edit.saved = edit.pending ?? edit.saved;
    edit.view.dispatch({ effects: edit.merge.reconfigure([]) });
    report(edit);
    notice(edit, labels.saved, false);
    nekox.retryPictures(false);
  }

  /// Takes another text for the file. Only what differs is replaced, so that the cursor stays where it is.
  function reload(id, raw) {
    const edit = edits.get(id);
    if (!edit) return;
    const file = read(raw);
    Object.assign(edit, { mark: file.mark, end: file.end, saved: file.doc });
    const [old, next] = [edit.view.state.doc.toString(), file.doc.toString()];
    let start = 0;
    const most = Math.min(old.length, next.length);
    while (start < most && old[start] === next[start]) start++;
    let end = 0;
    while (end < most - start && old[old.length - 1 - end] === next[next.length - 1 - end]) end++;
    const changes = { from: start, to: old.length - end, insert: file.doc.slice(start, next.length - end) };
    edit.view.dispatch({ changes, effects: edit.merge.reconfigure([]) });
    report(edit);
  }
  function reloadIfClean(id, raw) {
    const edit = edits.get(id);
    if (!edit || isDirty(edit)) return false;
    reload(id, raw);
    return true;
  }

  /// Shows where the file differs. Each place can be taken from there.
  function compare(id, raw) {
    const edit = edits.get(id);
    if (!edit) return;
    const file = read(raw);
    Object.assign(edit, { mark: file.mark, end: file.end, saved: file.doc });
    const merge = unifiedMergeView({
      original: file.doc,
      mergeControls: (type, action) => {
        const button = document.createElement('button');
        button.textContent = type === 'accept' ? '✓' : '↺';
        button.title = type === 'accept' ? labels.keepMine : labels.takeTheirs;
        button.onmousedown = action;
        return button;
      },
    });
    edit.view.dispatch({ effects: edit.merge.reconfigure(merge) });
    const first = edit.view.dom.querySelector('.cm-changedLine, .cm-deletedChunk');
    first?.scrollIntoView({ block: 'center' });
    report(edit);
    edit.view.focus();
  }

  addEventListener('resize', () => { if (shown) preview(shown, true); });

  return {
    open, leave, drop, take, saved, reload, reloadIfClean, compare,
    get drawing() { return drawing; },
    isOpen: (id) => edits.has(id),
    isDirty: (id) => edits.has(id) && isDirty(edits.get(id)),
    focus: () => shown?.view.focus(),
    find: () => {
      if (!shown) return;
      shown.view.focus();
      if (getCM(shown.view).state.vim.insertMode) Vim.handleKey(getCM(shown.view), '<Esc>', 'user');
      Vim.handleKey(getCM(shown.view), '/', 'user');
    },
    notice: (id, text, isError) => { if (edits.has(id)) notice(edits.get(id), text, isError); },
    setSplit: (split) => {
      document.body.classList.toggle('split', split);
      if (shown) preview(shown, true);
    },
    setLabels: (values) => { labels = values; },
    /// The next match of the last search, or the one before.
    step: (offset) => { if (shown && !getCM(shown.view).state.vim.insertMode) Vim.handleKey(getCM(shown.view), offset > 0 ? 'n' : 'N', 'user'); },
    // For the tests.
    view: () => shown?.view,
    press: (...names) => names.forEach((name) => Vim.handleKey(getCM(shown.view), name, 'user')),
    type: (text) => shown.view.dispatch(shown.view.state.replaceSelection(text)),
    ex: (line) => Vim.handleEx(getCM(shown.view), line),
  };
})();
