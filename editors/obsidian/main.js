// x-lang code blocks in Obsidian.
//
// Reading view highlights with Prism and the editor with a CodeMirror 5
// mode.  Both take their tokens from `next` below, so the two views agree.
// The three lists in NAMES are written by tools/dev/editor-grammars.x from
// lib/x/constructs.x; the rest is edited by hand, in step with the grammars
// in editors/sublime and editors/vscode.

const { Plugin, loadPrism } = require("obsidian");

const TAGS = ["x-lang", "x", "xon"];

const NAMES = {
  "constructs": /^(?:def|set!|fn|op|if|do|begin|let|match|cond|guard|def-class|def-record|def-generic|def-trait|and|or|lit|quasi|include|when|unless|import|provide|module|param|returns|example|sample|see|note|known-as)$/,
  "binders": /^(?:def|def-generic|def-trait)$/,
  "class-binders": /^(?:def-class|def-record)$/,
};

const NUMBER = /^[+-]?(?:0[xX][0-9a-fA-F]+|\d+(?:\/\d+|(?:\.\d+)?(?:[eE][+-]?\d+)?(?:[+-]\d+(?:\.\d+)?i|i|d|q\d+)?))$/;

// Each kind's Prism token and CodeMirror style.  Obsidian's theme gives the
// two in a pair the same colour.
const STYLES = {
  comment: ["comment", "comment"],
  string: ["string", "string"],
  escape: ["constant", "tag"],
  char: ["char", "string"],
  number: ["number", "number"],
  constant: ["boolean", "number"],
  keyword: ["keyword", "keyword"],
  definition: ["function", "builtin"],
  class: ["class-name", "type"],
  private: ["variable", "variable"],
  symbol: ["symbol", "tag"],
  operator: ["operator", "operator"],
  punctuation: ["punctuation", "punctuation"],
};

// What may come next inside each literal, one pattern a step.
const LITERALS = {
  string: [
    [/\\(?:x[0-9a-fA-F]{2}|.|$)/y, "escape"],
    [/"/y, "string", "pop"],
    [/[^"\\]+/y, "string"],
  ],
  interpolated: [
    [/\{\{|\}\}|\\(?:x[0-9a-fA-F]{2}|.|$)/y, "escape"],
    [/"/y, "string", "pop"],
    [/\{/y, "punctuation", "hole"],
    [/[^"\\{}]+|\}/y, "string"],
  ],
  regexp: [
    [/\\(?:.|$)/y, "escape"],
    [/\//y, "string", "pop"],
    [/[^\/\\]+/y, "string"],
  ],
};

const CODE = [
  [/;.*/y, "comment"],
  [/#"/y, "string", "interpolated"],
  [/"/y, "string", "string"],
  [/#\//y, "string", "regexp"],
  [/#\\(?:.[^\s();}]*|$)/uy, "char"],
  [/#?\(/y, "punctuation"],
  [/\)/y, "punctuation"],
  [/'[^\s();"'`,}][^\s();}]*/y, "symbol"],
  [/'|`|,@|,/y, "operator"],
];

const SPACE = /\s+/y;
const ATOM = /[^\s();"'`,}][^\s();}]*/y;

// stack: the literals and #"...{expr}..." holes the position is inside.
// expect: "head" after an opening paren, then "definition" or "class" after
// a construct that names one.
const start = () => ({ stack: [], expect: null });

function matchAt(re, line, pos) {
  re.lastIndex = pos;
  return re.exec(line);
}

function atomKind(atom, expect) {
  if (expect === "definition" || expect === "class") return expect;
  if (atom === "#t" || atom === "#f") return "constant";
  if (NUMBER.test(atom)) return "number";
  if (NAMES["constructs"].test(atom)) return "keyword";
  if (atom[0] === "%") return "private";
  return /^[A-Z]/.test(atom) ? "class" : null;
}

function expected(atom, expect) {
  if (expect !== "head") return null;
  if (NAMES["binders"].test(atom)) return "definition";
  return NAMES["class-binders"].test(atom) ? "class" : null;
}

// The token at POS in LINE: { end, kind }, kind null for plain text.
// Advances STATE.
function next(line, pos, state) {
  const inside = state.stack[state.stack.length - 1];
  const space = !LITERALS[inside] && matchAt(SPACE, line, pos);
  if (space) return { end: pos + space[0].length, kind: null };

  for (const [re, kind, move] of LITERALS[inside] || CODE) {
    const m = matchAt(re, line, pos);
    if (!m) continue;
    if (move === "pop") state.stack.pop();
    else if (move) state.stack.push(move);
    if (kind !== "comment") state.expect = m[0] === "(" ? "head" : null;
    return { end: pos + m[0].length, kind };
  }

  if (inside === "hole" && line[pos] === "}") {
    state.stack.pop();
    state.expect = null;
    return { end: pos + 1, kind: "punctuation" };
  }

  const atom = matchAt(ATOM, line, pos);
  if (!atom) return { end: pos + 1, kind: null };
  const kind = atomKind(atom[0], state.expect);
  state.expect = expected(atom[0], state.expect);
  return { end: pos + atom[0].length, kind };
}

// The whole of TEXT as Prism takes it: strings and Prism tokens.
function prismTokens(Prism, text) {
  const state = start();
  const out = [];
  text.split("\n").forEach((line, i) => {
    if (i > 0) out.push("\n");
    for (let pos = 0; pos < line.length; ) {
      const { end, kind } = next(line, pos, state);
      const piece = line.slice(pos, end);
      out.push(kind ? new Prism.Token(STYLES[kind][0], piece) : piece);
      pos = end;
    }
  });
  return out;
}

const mode = () => ({
  startState: start,
  copyState: (s) => ({ stack: s.stack.slice(), expect: s.expect }),
  token(stream, state) {
    const { end, kind } = next(stream.string, stream.pos, state);
    stream.pos = end;
    return kind && STYLES[kind][1];
  },
  lineComment: ";",
});

module.exports = class XLangPlugin extends Plugin {
  async onload() {
    this.addMode(window.CodeMirror);
    this.addGrammar(await loadPrism());
    this.app.workspace.onLayoutReady(() => this.redraw());
  }

  onunload() {
    this.redraw();
  }

  addMode(CodeMirror) {
    const info = { name: "x-lang", mime: "text/x-x-lang", mode: "x-lang", alias: ["x", "xon"] };
    CodeMirror.defineMode("x-lang", mode);
    CodeMirror.defineMIME(info.mime, "x-lang");
    CodeMirror.modeInfo.push(info);
    this.register(() => {
      CodeMirror.modeInfo.remove(info);
      delete CodeMirror.mimeModes[info.mime];
      delete CodeMirror.modes["x-lang"];
    });
  }

  // Prism wants a grammar to call a language known.  This one is empty; the
  // hook replaces what it made with prismTokens' answer.
  addGrammar(Prism) {
    const grammar = {};
    const hook = (env) => {
      if (env.grammar === grammar) env.tokens = prismTokens(Prism, env.code);
    };
    for (const tag of TAGS) Prism.languages[tag] = grammar;
    Prism.hooks.add("after-tokenize", hook);
    this.register(() => {
      for (const tag of TAGS) delete Prism.languages[tag];
      Prism.hooks.all["after-tokenize"].remove(hook);
    });
  }

  // Notes already open were drawn without x-lang, or with it at unload.
  redraw() {
    this.app.workspace.getLeavesOfType("markdown").forEach((leaf) => leaf.rebuildView());
  }
};
