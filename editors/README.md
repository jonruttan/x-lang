# Editor support

Syntax highlighting for x-lang (`.x` and `.xon` files) in Sublime Text, VS
Code or Codium, Vim and Neovim, and for x-lang code blocks in Obsidian.

| Directory | Editor | Holds |
|---|---|---|
| `sublime/` | Sublime Text 4 | `x.sublime-syntax`; `Comments.tmPreferences` (toggle comment writes `; `) |
| `vscode/` | VS Code, Codium | an extension: grammar, comment and bracket settings |
| `vim/` | Vim, Neovim | a plugin: filetype `xlang`, syntax, comment settings |
| `obsidian/` | Obsidian | a plugin: code blocks tagged `x-lang`, `x` or `xon` |

Every grammar follows `x/tool/syntax`, x-lang's own highlighter: comments,
strings and `#"…{expr}…"` interpolation (the code in a hole gets its own
colours), `#\` characters, numbers in every tower form, `#t`/`#f`, `#/…/`
regexes, `'symbols` and the quote forms. Constructs are keywords, a name
starting with a capital is a class, and a name starting with `%` is a
private. The name after `def`, `def-generic` and `def-trait` is a function
definition, and after `def-class` and `def-record` a class definition, so
in Sublime Text and VS Code it appears in Goto Symbol and the Outline.

Doc prose is Markdown, and the Sublime Text and VS Code grammars colour it
as Markdown inside the string: code spans, bold and italic, links, list
markers, headings and fenced blocks. Prose is the string after `(doc` or
`(doc NAME`, `(note`, `(param NAME TYPE` and `(returns TYPE`. An `(example
...)` string is code and stays a plain string, and so does the description
at the end of a `(doc (def ...) ...)` form, which a grammar cannot tell from
code. This part is those two editors' own: `x/tool/syntax`, Vim and Obsidian
colour a doc string as a string.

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

Vim, then Neovim. Each loads the directory as a package:

```sh
mkdir -p ~/.vim/pack/x-lang/start && ln -s "$PWD/editors/vim" ~/.vim/pack/x-lang/start/x-lang
```

```sh
mkdir -p ~/.local/share/nvim/site/pack/x-lang/start && ln -s "$PWD/editors/vim" ~/.local/share/nvim/site/pack/x-lang/start/x-lang
```

Both editors call `.x` files `rpcgen`; the plugin sets `xlang` over that.
Colours need `syntax on` and `filetype plugin on` in a `.vimrc`; Neovim has
both on already. For x-lang code blocks in Markdown files, Vim also needs
`let g:markdown_fenced_languages = ['x=xlang', 'x-lang=xlang']`. Neovim
colours Markdown with tree-sitter, which has no x-lang parser, so code blocks
there stay plain.

Obsidian, with `VAULT` set to the vault's directory:

```sh
mkdir -p "$VAULT/.obsidian/plugins" && cp -R editors/obsidian "$VAULT/.obsidian/plugins/x-lang"
```

Then turn on **x-lang** under Settings, Community plugins. It colours
Reading view and the editor, with the theme's own code colours.

## The construct names

The keyword list comes from `lib/x/constructs.x`. When a construct is added
there, regenerate the lists in every grammar from the repository root:

```sh
sh x.sh --no-pin -q -f tools/dev/editor-grammars.x
```

`-- --check` reports a stale grammar and exits 1; a directory after `--`
works on that checkout in place of the current one. The rest of each grammar
is written by hand. A change to one grammar is made to the others as well.
