# Dom: a page's element tree, as (Html tree) answers it
# @weight 1

(Html tree) answers the elements (Html parse) reads, before any block is
made of them, as x/codec/dom's nodes; (Dom) reads and searches them.

## the tree

### the head, a title, a script and a style are kept, a script's text as written; names lowered; white space alone left out of the outline

```x
(do (import x/codec/html) (import x/codec/dom)
  (Dom outline (Html tree "<!DOCTYPE html><HTML><Head><Title>T</title><script>if (a<b) x(\"&lt;\")</script><style>p{}</style></head><body>\n <P CLASS=x title='say \"hi\"'>one &amp; <b>two</b></p><!-- c -->\n</body></html>")))
```
---
    "html\n  head\n    title\n      \"T\"\n    script\n      \"if (a<b) x(\\\"&lt;\\\")\"\n    style\n      \"p{}\"\n  body\n    p class=\"x\" title=\"say \\\"hi\\\"\"\n      \"one & \"\n      b\n        \"two\"\n"

### elements closed by what follows them, as (Html parse) closes them

```x
(do (import x/codec/html) (import x/codec/dom)
  (Dom outline (Html tree "<p>a<ul><li>b<li>c</ul><table><tr><td>d<td>e</table>")))
```
---
    "p\n  \"a\"\nul\n  li\n    \"b\"\n  li\n    \"c\"\ntable\n  tr\n    td\n      \"d\"\n    td\n      \"e\"\n"

### (Html parse) still drops what the tree keeps

```x
(do (import x/codec/html)
  (Html parse "<head><title>T</title><script>s</script></head><style>p{}</style><p>a</p>"))
```
---
    (('paragraph ("a")))

## reading a node

### kind, name, attributes, children, parent and text

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<p id=a title='x &amp; y'>one <b>two</b> three</p>"))
  (def p (first (Dom children t)))
  (def b (first (Dom by-tag "b" t)))
  (list (Dom kind t) (Dom name t) (Dom kind p) (Dom name p) (Dom attrs p) (Dom attr "title" p) (Dom attr "class" p)
        (List map (fn (_ n) (Dom name n)) (Dom children p)) (Dom name (Dom parent b)) (Dom parent t)
        (Dom text p) (Dom kind (first (Dom children b))) (Dom name (first (Dom children b)))))
```
---
    ('document "#document" 'element "p" (("id" . "a") ("title" . "x & y")) "x & y" () ("#text" "b" "#text") "p" () "one two three" 'text "#text")

### walk visits a node before its children, in document order

```x
(do (import x/codec/html) (import x/codec/dom)
  (def names ())
  (Dom walk (fn (_ n) (set! names (pair (Dom name n) names))) (Html tree "<p>a<b>b</b></p><hr>"))
  (List reverse names))
```
---
    ("#document" "p" "#text" "b" "#text" "hr")

## searching

### by id the first in document order; by tag every one, names lowered; by class a word of the class attribute

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<div id=top><p class='x y'>a</p><p class=xy>b</p><p class=' y x '>c</p><p id=top>d</p></div>"))
  (def texts (fn (_ l) (List map (fn (_ n) (Dom text n)) l)))
  (list (texts (Dom by-class "x" t)) (texts (Dom by-class "xy" t)) (texts (Dom by-class "z" t))
        (Dom name (Dom by-id "top" t)) (Dom by-id "none" t)
        (texts (Dom by-tag "p" t)) (Dom by-tag "P" t)))
```
---
    (("a" "c") ("b") () "div" () ("a" "b" "c" "d") ())
