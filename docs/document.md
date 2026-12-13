# The Document Tree

A document is a list of blocks. A reader of a format answers one and a
writer takes one, so a format needs one reader and one writer to convert to
and from every other.

| Module | Reads | Writes |
|---|---|---|
| `x/codec/markdown` | `(Markdown parse TEXT)` | `(Markdown html BLOCKS)`, HTML |
| `x/codec/html` | `(Html parse TEXT)` | |
| `x/codec/pdf-text` | `(PdfText parse BYTES LENGTH)` | |
| `x/codec/markdown-write` | | `(MarkdownWrite text BLOCKS)`, Markdown |
| `x/codec/pdf-write` | | `(PdfWrite bytes BLOCKS)`, a PDF file |
| `x/tui/page` | | `(Page markdown BLOCKS WIDTH)`, lines for a terminal |

An HTML page also has an element tree, which is not a document:
`(Html tree TEXT)` answers its elements, head and scripts included, as
`x/codec/dom`'s nodes, read and searched by the `Dom` class.

`x/codec/document` holds the tree's definition as data and checks a tree
against it:

```x
(import x/codec/document)
(Document blocks)        ; the block nodes, each (NAME KIND...)
(Document inlines)       ; the inline nodes
(Document check BLOCKS)  ; nil, or the first fault as (NAME PART NODE)
```

## Formats

`Document` names the formats and reads or writes a document in one by
its name, so a caller need not know which module holds a format:

```x
(Document formats)                ; (("markdown" (".md" ...)) ("html" ...) ("pdf" ...) ("text" ...))
(Document format "notes.md")       ; "markdown": by the name's ending
(Document format NAME BYTES)      ; "pdf" for a PDF's signature, whatever the name
(Document read FORMAT TEXT)       ; (TITLE . BLOCKS)
(Document write FORMAT BLOCKS)    ; the file, (BUF START LENGTH)
(Document title BLOCKS)           ; the first heading's text, or nil
```

`(Document read)` answers the format's own title before the blocks: an
HTML page's `<title>`, a PDF's `/Title`, nil for a format with none.  It
takes the bytes' count after the text, which a PDF needs.  `(Document
write)` takes a title and the columns of text after the blocks; a title
of nil is the document's first heading, and the columns are 80 unless
given.  The text format is read as one code block that keeps its lines,
and written as `x/tui/page` lays the document out.  A reader or writer
is loaded when its format is first asked for.

A format is added to the table in `lib/x/codec/document.x` with its
reader, its writer, or both.

## Nodes

A node is a list led by its name, a symbol, then its parts in order. The
tree is lists, strings, symbols, integers, `#t`, `#f` and nil, and nothing
else: a reader builds it with `list`, and a writer reads it with `first` and
`rest`.

### Blocks

| Node | Meaning |
|---|---|
| `(heading LEVEL INLINES)` | A heading, LEVEL 1 to 6 |
| `(paragraph INLINES)` | A paragraph |
| `(code-block INFO TEXT)` | Preformatted text. INFO names its language, `""` for none; TEXT keeps its line ends |
| `(block-quote BLOCKS)` | A quotation |
| `(list ORDERED? START TIGHT? ITEMS)` | A list. ITEMS is a list of items, each a list of blocks |
| `(thematic-break)` | A rule between sections |
| `(html-block TEXT)` | HTML carried through as it was written |
| `(table HEADER? ALIGNS ROWS)` | A table. ROWS is a list of rows, each a list of cells, each a list of inlines |

In a list, START is the number of an ordered list's first item, and nil for
a list with no numbers. TIGHT? is `#t` when the items' paragraphs are set
with no space between them.

In a table, HEADER? is `#t` when the first row is a header. ALIGNS holds a
column's alignment, `left`, `center`, `right`, or nil for none, one a
column. A row may have fewer cells than another; a writer sets the missing
ones empty.

### Inlines

INLINES is a list of strings and inline nodes. A string is text.

| Node | Meaning |
|---|---|
| `(emph INLINES)` | Emphasis |
| `(strong INLINES)` | Strong emphasis |
| `(code TEXT)` | A code span |
| `(softbreak)` | A line end in the source that a writer may set as a space |
| `(hardbreak)` | A line end a writer keeps |
| `(link DESTINATION TITLE INLINES)` | A link; TITLE is nil for none |
| `(image DESTINATION TITLE INLINES)` | An image; INLINES is its alternative text |
| `(html-inline TEXT)` | HTML carried through as it was written |
| `(field TYPE NAME VALUE ON OPTIONS FORM)` | A form's field, as `x/codec/html` describes it |
| `(styled STYLE INLINES)` | Inlines drawn in a terminal cell's style (`x/tui/style`), as `x/codec/css` lays a page out |

## What a writer may rely on

- Every node is one of those above, with exactly the parts shown. `(Document
  check)` answers nil for the tree.
- Text is UTF-8 with character references already decoded, and
  destinations and titles are decoded too. A writer escapes for its own
  format.
- Blocks hold blocks only through `block-quote` and `list`; inlines hold
  inlines only through `emph`, `strong`, `link`, `image` and `styled`, and
  a `table`'s cells hold inlines.
- A node a writer has no form for has a plain reading: an `image` is its
  alternative text, a `field` its value, a `table` a paragraph a row with
  its cells parted by ` | `, `html-block` and `html-inline` nothing, a
  `styled` its inlines, and a `softbreak` a space.

## What a reader must do

- Answer only the nodes above. Structure the format has and the tree does
  not is set with the nodes there are, as `x/codec/html` sets a definition
  list as paragraphs.
- Decode the format's escapes, so that no text in the tree is written in
  the source format's notation.
- Pass `(Document check)`: a reader's spec checks what it answers.

## Adding a node

A node is added to the table in `lib/x/codec/document.x`, to this page, and
to each writer, in one change. A reader may answer the node once every
writer takes it.
