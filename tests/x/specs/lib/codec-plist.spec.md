# Plist: XML property lists
# @weight 1

### each element is its value; an empty element, a comment and a CDATA section are read as XML has them

```x
(do (import x/codec/plist)
  (def d (Plist parse "<?xml version='1.0'?>\n<!DOCTYPE plist PUBLIC 'a' 'b'>\n<plist version='1.0'><dict>\n<key>a &amp; b</key><string/><key>c</key><true/><key>d</key><false/><!-- a > b --><key>e</key><string><![CDATA[q<r>]]>s</string><key>f</key><array><string>x\n y</string><integer>-3</integer><real>1.5</real><array/></array></dict></plist>\n"))
  (List map (fn (_ k) (d get k)) (list "a & b" "c" "d" "e" "f")))
```
---
    ("" #t #f "q<r>s" ("x\n y" -3 "1.5" ()))

### text that is not a property list is refused

Nothing, plain text, another document, a key with no value, an element not
closed, an integer that is not one, text after the end, text cut short, and
an element property lists do not have.

```x
(do (import x/codec/plist)
  (List map (fn (_ s) (guard (e (Err label e)) (Plist parse s)))
    (list "" "hello" "<html></html>" "<plist><dict><key>a</key></dict></plist>" "<plist><string>a</plist>"
          "<plist><integer>1x</integer></plist>" "<plist><string>a</string></plist>x" "<plist><string>a" "<plist><foo/></plist>")))
```
---
    ('value 'value 'value 'value 'value 'value 'value 'value 'value)
