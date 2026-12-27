// What the document window needs of CodeMirror, as one script. See ../../Resources/DocumentViewer/VENDOR.md.
export { Compartment, EditorSelection, EditorState, Prec, Text } from '@codemirror/state';
export { EditorView, drawSelection, highlightActiveLine, highlightSpecialChars, keymap, lineNumbers, scrollPastEnd } from '@codemirror/view';
export { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands';
export { HighlightStyle, bracketMatching, syntaxHighlighting } from '@codemirror/language';
export { deleteMarkupBackward, insertNewlineContinueMarkup, markdownLanguage } from '@codemirror/lang-markdown';
export { unifiedMergeView } from '@codemirror/merge';
export { tags } from '@lezer/highlight';
export { Vim, getCM, vim } from '@replit/codemirror-vim';
