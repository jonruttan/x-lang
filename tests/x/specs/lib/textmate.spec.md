# Textmate: TextMate themes as x theme files
# @weight 1

## a theme's rules become a row a class

### the closest rule gives each setting; a later rule wins a tie; the theme's own foreground is the rest's

The rules below, in order: a later `keyword` changes the colour and leaves the
font style; `constant.character - string` passes over an escape in a string,
so `string constant` has it; a selector with an operator that is not read is
left out; `variable.oth` is not `variable.other`; and `source.python` is not
x. A colour that is part transparent is mixed with the background.

```x
(do (import x/tool/textmate)
  (def theme "<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<plist version=\"1.0\"><dict>
<key>name</key><string>Two  Tones!</string>
<key>settings</key><array>
<dict><key>settings</key><dict><key>background</key><string>#000000</string><key>foreground</key><string>#111</string></dict></dict>
<dict><key>scope</key><string>comment</string><key>settings</key><dict><key>foreground</key><string>#808080</string><key>fontStyle</key><string>italic</string></dict></dict>
<dict><key>scope</key><string>constant</string><key>settings</key><dict><key>foreground</key><string>#0000FF</string></dict></dict>
<dict><key>scope</key><string>constant.character - string</string><key>settings</key><dict><key>foreground</key><string>#00FF00</string></dict></dict>
<dict><key>scope</key><string>string constant</string><key>settings</key><dict><key>foreground</key><string>#FFFF00</string></dict></dict>
<dict><key>scope</key><string>keyword, support</string><key>settings</key><dict><key>foreground</key><string>#FF0000</string><key>fontStyle</key><string>bold underline</string></dict></dict>
<dict><key>scope</key><string>keyword</string><key>settings</key><dict><key>foreground</key><string>#FF000080</string></dict></dict>
<dict><key>scope</key><string>(string | keyword)</string><key>settings</key><dict><key>foreground</key><string>#123456</string></dict></dict>
<dict><key>scope</key><string>invalid</string><key>settings</key><dict><key>background</key><string>#FFFFFF</string></dict></dict>
<dict><key>scope</key><string>variable.oth</string><key>settings</key><dict><key>foreground</key><string>#ABCDEF</string></dict></dict>
<dict><key>scope</key><string>source.python</string><key>settings</key><dict><key>foreground</key><string>#ABCDEF</string></dict></dict>
</array></dict></plist>")
  (Textmate form theme))
```
---
    ('theme 'two-tones ('comment ('italic) "#808080" ()) ('string () "#111111" ()) ('char () "#00ff00" ()) ('number () "#0000ff" ()) ('keyword ('bold 'underline) "#800000" ()) ('constant () "#0000ff" ()) ('class ('bold 'underline) "#ff0000" ()) ('private () "#111111" ()) ('name () "#111111" ()) ('punct () "#111111" ()) ('operator ('bold 'underline) "#800000" ()) ('escape () "#ffff00" ()) ('error () "#111111" "#ffffff"))

### the file it writes is one Theme reads, every class drawn as the form says

```x
(do (import x/tool/textmate) (import x/tool/syntax) (import x/sys/file) (import x/sys/posix)
  (def text "<plist><dict><key>settings</key><array><dict><key>settings</key><dict><key>foreground</key><string>#ABCDEF</string></dict></dict><dict><key>scope</key><string>comment</string><key>settings</key><dict><key>fontStyle</key><string>italic bold</string></dict></dict></array></dict></plist>")
  (def was (Theme current)) (def colour (Sys getenv "COLORTERM"))
  (def tmp (File temp "/tmp/x-spec-textmate-"))
  (File close (first tmp))
  (File write-all (rest tmp) (Textmate file text 'spec-plain))
  (Theme load! (rest tmp))
  (File unlink (rest tmp))
  (Sys setenv "COLORTERM" "truecolor")
  (def seen (list ((Theme current) name) (Syntax sgr 'comment) (Syntax sgr 'keyword) (Syntax sgr 'name)))
  (Sys setenv "COLORTERM" (if (null? colour) "" colour))
  (Theme forget!) (Theme use! was)
  seen)
```
---
    ('spec-plain "\x1b[1;3;38;2;171;205;239m" "\x1b[38;2;171;205;239m" "\x1b[38;2;171;205;239m")

### a name becomes a symbol a theme file can hold; a theme with none must be given one

```x
(do (import x/tool/textmate)
  (def named
    (fn (_ name)
      (guard (e (Err label e))
        (first (rest (Textmate form (Str8 append "<plist><dict><key>name</key><string>" name "</string><key>settings</key><array><dict/></array></dict></plist>")))))))
  (List map named (list "Sunburst" "Blue (SL)" "1984" "" "  ")))
```
---
    ('sunburst 'blue-sl 'theme-1984 'value 'value)

### text that is not a theme is refused

```x
(do (import x/tool/textmate)
  (List map (fn (_ text) (guard (e (Err label e)) (Textmate form text)))
    (list "" "{\"name\": \"Dark\"}" "<plist><string>a</string></plist>" "<plist><dict/></plist>")))
```
---
    ('value 'value 'value 'value)
