# Editor support

Syntax highlighting for x-lang (`.x` and `.xon` files) in Sublime Text and
in VS Code or Codium.

| Directory | Editor | Holds |
|---|---|---|
| `sublime/` | Sublime Text 4 | `x.sublime-syntax`; `Comments.tmPreferences` (toggle comment writes `; `) |
| `vscode/` | VS Code, Codium | an extension: grammar, comment and bracket settings |

Both grammars follow `x/tool/syntax`, x-lang's own highlighter: comments,
strings and `#"…{expr}…"` interpolation (the code in a hole gets its own
colours), `#\` characters, numbers in every tower form, `#t`/`#f`, `#/…/`
regexes, `'symbols` and the quote forms. Constructs are keywords, a name
starting with a capital is a class, and a name starting with `%` is a
private. The name after `def`, `def-generic` and `def-trait` is a function
definition, and after `def-class` and `def-record` a class definition, so
it appears in Goto Symbol and the Outline.

Doc prose is Markdown, and both grammars colour it as Markdown inside the
string: code spans, bold and italic, links, list markers, headings and
fenced blocks. Prose is the string after `(doc` or `(doc NAME`, `(note`,
`(param NAME TYPE` and `(returns TYPE`. An `(example ...)` string is code
and stays a plain string, and so does the description at the end of a
`(doc (def ...) ...)` form, which a grammar cannot tell from code. This
part is the editors' own: `x/tool/syntax` colours a doc string as a string.

## Install

Sublime Text, from the repository root (on Linux the directory is
`~/.config/sublime-text/Packages`):

```sh
ln -s "$PWD/editors/sublime" "$HOME/Library/Application Support/Sublime Text/Packages/x-lang"
```

A user setting that maps `x` to another syntax wins over this one. Check
`Packages/User/` for a `*.sublime-settings` file that lists `"x"` under
`extensions`, and remove that entry.

Codium (for VS Code, use `~/.vscode/extensions`):

```sh
cp -R editors/vscode ~/.vscode-oss/extensions/jonruttan.x-lang-0.1.0
```

Then run **Developer: Reload Window**.

## The construct names

The keyword list comes from `lib/x/constructs.x`. When a construct is added
there, regenerate the lists in both grammars from the repository root:

```sh
sh x.sh --no-pin -q -f tools/dev/editor-grammars.x
```

`-- --check` reports a stale grammar and exits 1; a directory after `--`
works on that checkout in place of the current one. The rest of each grammar
is written by hand. A change to one grammar is made to the other as well.
