# HTML codec: a page as Markdown's blocks, and character references
# @weight 1

(Html parse) answers a page as the blocks (Markdown parse) answers, so
x/tui/page lays it out unchanged; (Html title) its <title>.  (Entity
decode) and (Entity at) read character references for both codecs.

## blocks

### headings and paragraphs; head, script, style and comments dropped; white space collapsed

```x
(do (import x/codec/html)
  (Html parse "<!DOCTYPE html>\n<html><head><title>T</title><style>p{}</style><script>'<p>'</script></head>\n<body>\n <h2>Two</h2>\n <p>one\n  two <!-- c --> three</p>\n<div>stray <span>text</span></div>\n</body></html>"))
```
---
    (('heading 2 ("Two")) ('paragraph ("one two three")) ('paragraph ("stray text")))

### lists nest; an ol keeps its start; an li closes the one before it; what is not an li joins the item before it

```x
(do (import x/codec/html)
  (Html parse "<ul><li>x<ul><li>y</ul><li>z</ul><ol start=\"3\"><li>c<li>d<p>e</ol>"))
```
---
    (('list #f () #t ((('paragraph ("x")) ('list #f () #t ((('paragraph ("y")))))) (('paragraph ("z"))))) ('list #t 3 #t ((('paragraph ("c"))) (('paragraph ("d")) ('paragraph ("e"))))))

### a table is a table, its thead row a header and an empty cell kept, its caption a paragraph first; a dl's terms bold

```x
(do (import x/codec/html)
  (Html parse "<table><caption>Cap</caption><thead><tr><th>H1<th>H2</thead><tr><td>a<td><b>b</b><tr><td></td><td>only</table><dl><dt>Term<dd>Def</dl>"))
```
---
    (('paragraph ("Cap")) ('table #t (() ()) ((("H1") ("H2")) (("a") (('strong ("b")))) (() ("only")))) ('paragraph (('strong ("Term")))) ('paragraph ("Def")))

### a first row of th is a header with its cells' alignments; a th in another row is bold; a short row and a row with no cells

```x
(do (import x/codec/html)
  (list (Html parse "<table><tr><th align=Right>n<th align=center>m<th>o<tr><th>k<td>v<tr></table>")
        (Html parse "<table><tr><th>k<td>v</table>")))
```
---
    ((('table #t ('right 'center ()) ((("n") ("m") ("o")) ((('strong ("k"))) ("v") ())))) (('table #f (() ()) (((('strong ("k"))) ("v"))))))

### pre keeps its text, its language from a class; hr; block quotes; a heading closes an open one

```x
(do (import x/codec/html)
  (Html parse "<pre><code class=\"language-x\">\n(a\n b)</code></pre><pre class=\"language-c\">x\r\ny</pre><hr/><blockquote><p>q1<p>q2</blockquote><h1>H<h2>sub"))
```
---
    (('code-block "x" "(a\n b)\n") ('code-block "c" "x\ny\n") ('thematic-break) ('block-quote (('paragraph ("q1")) ('paragraph ("q2")))) ('heading 1 ("H")) ('heading 2 ("sub")))

### empty text, and white space alone, have no blocks

```x
(do (import x/codec/html)
  (list (Html parse "") (Html parse " \n\t ") (Html parse "<p> </p><div></div>")))
```
---
    (() () ())

## inlines

### links with titles, strong, emphasis, code, a line break, an image; an anchor with no href is its text

```x
(do (import x/codec/html)
  (Html parse "<p>see <a href=\"/u\" title=\"t\">the <b>bold <i>both</i></b> page</a>, <code> a  b </code><br>\n<img src=x.png alt=\"an image\"> and <a name=top>anchor</a> <em>e</em>.</p>"))
```
---
    (('paragraph ("see " ('link "/u" "t" ("the " ('strong ("bold " ('emph ("both")))) " page")) ", " ('code "a b") ('hardbreak) ('image "x.png" () ("an image")) " and anchor " ('emph ("e")) ".")))

### an img is an image: its src, its title or nil, its alt text collapsed or no inlines; one inside a link, one alone in a paragraph

```x
(do (import x/codec/html)
  (Html parse "<p>a <img src=\"p.png\" title=\"The &amp; title\" alt=\"  two\n  words \">b</p><p><img src=\"q.gif\"> <img alt=\"no src\"></p><p><a href=\"/u\"><img src=\"r.png\" alt=\"linked\"></a></p><p><img src=\"s.png\" alt=\"\"></p>"))
```
---
    (('paragraph ("a " ('image "p.png" "The & title" ("two words")) "b")) ('paragraph (('image "q.gif" () ()) " " ('image "" () ("no src")))) ('paragraph (('link "/u" () (('image "r.png" () ("linked")))))) ('paragraph (('image "s.png" () ()))))

### entities decode in text and attributes; a < that starts no tag is text; a trailing br and spaces come off

```x
(do (import x/codec/html)
  (Html parse "<p>&lt;a&gt; &amp; &copy; &#169; &#xA9; &hearts; &nope;</p><p>5 < 6 <a href=\"?a=1&amp;b=2\">q</a> <br> </p>"))
```
---
    (('paragraph ("<a> & © © © ♥ &nope;")) ('paragraph ("5 < 6 " ('link "?a=1&b=2" () ("q")))))

## tolerance

### names in any case, attributes in either quote or none, p and td unclosed, a stray close tag, a block inside a link

```x
(do (import x/codec/html)
  (Html parse "<P CLASS=foo>one<P>two</b><TABLE><TR><TD>a<TD>b</TABLE><div><A HREF='/x'><div>in a link</div></A></div>"))
```
---
    (('paragraph ("one")) ('paragraph ("two")) ('table #f (() ()) ((("a") ("b")))) ('paragraph (('link "/x" () ("in a link")))))

### iframe is dropped, parting blocks; a select and a textarea outside any form are fields in none; a page with no html, head or body

```x
(do (import x/codec/html)
  (Html parse "<select><option>a<option>b</select><textarea>t</textarea><iframe>f</iframe>just <b>text</b>"))
```
---
    (('paragraph (('field 'select () "a" #f (("a" . "a") ("b" . "b")) ()) ('field 'textarea () "t" #f () ()))) ('paragraph ("just " ('strong ("text")))))

### a name the parse does not know is phrasing and its close tag closes it; a known name in any case is the one known

```x
(do (import x/codec/html)
  (Html parse "<foo><p>a</foo><x-y>b<custom>c</custom>d</x-y><DIV>e</div><h3>f</h3><H2>g<h4>h</h4></h2><textarea>q</TEXTAREA>"))
```
---
    (('paragraph ("abcd")) ('paragraph ("e")) ('heading 3 ("f")) ('heading 2 ("g")) ('heading 4 ("h")) ('paragraph (('field 'textarea () "q" #f () ()))))

## forms

### a form's fields are inlines, each with its form: inputs by type, a textarea, a select with its options and the one selected, boxes, buttons; a type=button is a button, and a reset is nothing

```x
(do (import x/codec/html)
  (Html parse "<form action=\"/s\" method=POST><p>Q: <input name=q value=\"a b\"> <input type=hidden name=h value=1><input type=checkbox name=c checked> <input type=radio name=r value=x> <select name=s><option>One<optgroup><option value=2 selected>Two</optgroup></select> <textarea name=t>\nline</textarea> <button name=b>Go</button> <input type=submit value=Send> <input type=reset value=Clear></p></form><form><input type=search name=z><button type=button>No</button><input type=button value=Do><button type=button></button><button type=reset>R</button></form><input type=password name=p>"))
```
---
    (('paragraph ("Q: " ('field 'text "q" "a b" #f () (0 "/s" 'post 'urlencoded)) " " ('field 'hidden "h" "1" #f () (0 "/s" 'post 'urlencoded)) ('field 'checkbox "c" "on" #t () (0 "/s" 'post 'urlencoded)) " " ('field 'radio "r" "x" #f () (0 "/s" 'post 'urlencoded)) " " ('field 'select "s" "2" #f (("One" . "One") ("2" . "Two")) (0 "/s" 'post 'urlencoded)) " " ('field 'textarea "t" "line" #f () (0 "/s" 'post 'urlencoded)) " " ('field 'submit "b" "Go" #f (("Go" . "Go")) (0 "/s" 'post 'urlencoded)) " " ('field 'submit () "Send" #f () (0 "/s" 'post 'urlencoded)))) ('paragraph (('field 'search "z" "" #f () (1 "" 'get 'urlencoded)) ('field 'button () "No" #f (("No" . "No")) (1 "" 'get 'urlencoded)) ('field 'button () "Do" #f () (1 "" 'get 'urlencoded)) ('field 'button () "" #f (("" . "")) (1 "" 'get 'urlencoded)))) ('paragraph (('field 'password "p" "" #f () ()))))

### a field keeps its place among the text: a label, a list item, a table cell; an unknown input type is text; a button's value and its text are both kept, a button with no text is Submit

```x
(do (import x/codec/html)
  (Html parse "<form><label>Name <input type=tel name=n></label><ul><li><input type=checkbox name=a> a</ul><table><tr><td>k<td><input name=v value=1></table><button name=b value=1>Send</button><button></button></form>"))
```
---
    (('paragraph ("Name " ('field 'text "n" "" #f () (0 "" 'get 'urlencoded)))) ('list #f () #t ((('paragraph (('field 'checkbox "a" "on" #f () (0 "" 'get 'urlencoded)) " a"))))) ('table #f (() ()) ((("k") (('field 'text "v" "1" #f () (0 "" 'get 'urlencoded)))))) ('paragraph (('field 'submit "b" "1" #f (("1" . "Send")) (0 "" 'get 'urlencoded)) ('field 'submit () "Submit" #f (("Submit" . "Submit")) (0 "" 'get 'urlencoded)))))

### a file input is a field with no value; a form's enctype names its encoding, multipart/form-data in any case, anything else urlencoded

```x
(do (import x/codec/html)
  (Html parse "<form method=post enctype=Multipart/Form-Data action=/up><input type=file name=f value=x.txt><input name=t></form><form enctype=text/plain><input type=file></form>"))
```
---
    (('paragraph (('field 'file "f" "" #f () (0 "/up" 'post 'multipart)) ('field 'text "t" "" #f () (0 "/up" 'post 'multipart)))) ('paragraph (('field 'file () "" #f () (1 "" 'get 'urlencoded)))))

## title

### the <title>'s text, collapsed; nil with none or an empty one; a title in a script is not one

```x
(do (import x/codec/html)
  (list (Html title "<html><head><script>'<title>no</title>'</script><title> A &amp;\n B </title></head>")
        (Html title "<p>no title") (Html title "<title> </title>")))
```
---
    ("A & B" () ())

## a tree's blocks

### an unchanged tree's blocks are the page's: lists, pre, tables, forms, a head and its script

```x
(do (import x/codec/html)
  (List map (fn (_ s) (equal? (Html parse s) (Html blocks (Html tree s))))
    (list "<ul><li>one<li><a href=/u title='t'>two</a></UL>"
          "<pre>\nx &lt; y\n</pre><hr><blockquote>q</blockquote>"
          "<form action=/s><input name=q> <input type=submit value=Go></form><form method=post><textarea name=t>a&amp;b</textarea></form>"
          "<table><caption>c</caption><tr><th>h<td>d</table><dl><dt>t<dd>d</dl>"
          "<head><title>x</title><script>a<b</script></head><body><p>one<p>two<div>x<span>y</span></div>"
          "<select name=s><option value=1>one<option selected>two</select><button>b</button><img src=a.png alt=A>")))
```
---
    (#t #t #t #t #t #t)

### a changed tree's blocks: new text, an item added, a paragraph taken away, a link's href set

```x
(do (import x/codec/html)
  (def t (Html tree "<p id=a>one</p><ul id=u><li>x</ul><p id=r>gone</p><a id=l href=/old>go</a>"))
  (Dom text! "two" (Dom by-id "a" t))
  ((fn (_ li) (Dom append! (Dom run "y") li) (Dom append! li (Dom by-id "u" t))) (Dom element "li"))
  (Dom remove! (Dom by-id "r" t))
  (Dom attr! "href" "/new" (Dom by-id "l" t))
  (Html blocks t))
```
---
    (('paragraph ("two")) ('list #f () #t ((('paragraph ("x"))) (('paragraph ("y"))))) ('paragraph (('link "/new" () ("go")))))

### forms are numbered by their place in the tree as it stands

```x
(do (import x/codec/html)
  (def t (Html tree "<form id=f action=/a><input name=a></form><form action=/b><input name=b></form>"))
  (Dom remove! (Dom by-id "f" t))
  (Html blocks t))
```
---
    (('paragraph (('field 'text "b" "" #f () (0 "/b" 'get 'urlencoded)))))

## layout

### a page laid out by x/tui/page, as Markdown is

```x
(do (import x/codec/html) (import x/tui/page)
  (def p (Page markdown (Html parse "<h1>Hi</h1><p>see <a href=/u>this link</a> here</p><ul><li>one<li>two</ul>") 20))
  (list (List map (fn (_ i) (Page line-text p i)) (List range 0 (Page count p))) (Page links p)))
```
---
    (("Hi" "" "see this link here" "" "• one" "• two") (("/u" () ((2 4 9)))))

## Entity

### named, decimal and hex references; what is not one stays

```x
(do (import x/codec/entity)
  (list (Entity decode "&lt;&eacute;&mdash;&#65;&#x42;&#X43; &amp &nope; & &#;")
        (Entity at "x&quot;" 1) (Entity at "x&quot;" 0) (Entity at "&#0;&#55296;&#1114112;" 0)))
```
---
    ("<é—ABC &amp &nope; & &#;" ("\"" . 7) () ("�" . 4))
