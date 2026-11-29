# Bytes
# @weight 1

Binary buffers that carry their length.  A string's own length stops at
its first NUL, so every case here puts NULs where a length would lose
them: at the start, in the middle and at the end.

## regions

### of-hex, hex, length and ref keep every NUL

```x
(do
  (import x/codec/bytes)
  (def %by-r (Bytes of-hex "00ff0000ab00"))
  (write (list (Bytes length %by-r) (Bytes hex %by-r) (Bytes ref %by-r 1) (Bytes ref %by-r 4))))
```
---
    (6 "00ff0000ab00" 255 171)

### copy, sub and join

```x
(do
  (import x/codec/bytes)
  (def %bj-r (Bytes of-hex "0011002233"))
  (write (list (Bytes hex (Bytes sub %bj-r 1 3))
               (Bytes hex (Bytes copy (Bytes sub %bj-r 2 3)))
               (Bytes hex (Bytes join (Bytes sub %bj-r 0 2) "ab" (Bytes of-hex "00")))
               (Bytes length (Bytes join))
               (guard (e (e msg)) (Bytes sub %bj-r 3 3)))))
```
---
    ("110022" "002233" "0011616200" 0 "Bytes sub: past the end of the region")

### same? compares every byte, NULs included

```x
(do
  (import x/codec/bytes)
  (write (list (Bytes same? (Bytes of-hex "000102") (Bytes sub (Bytes of-hex "ff000102") 1 3))
               (Bytes same? (Bytes of-hex "000102") (Bytes of-hex "000103"))
               (Bytes same? (Bytes of-hex "00") (Bytes of-hex "0000")))))
```
---
    (#t #f #f)

### zeros answers n bytes of 0, an odd count and none included

A buffer from str-make holds spaces, so a byte zeros leaves unset reads 32.

```x
(do
  (import x/codec/bytes)
  (def %bz-r (Bytes zeros 7))
  (write (list (Bytes length %bz-r) (Bytes hex %bz-r)
               (Bytes length (Bytes zeros 0)) (Bytes hex (Bytes zeros 0)))))
```
---
    (7 "00000000000000" 0 "")

### random answers the bytes asked for, and two draws differ

```x
(do
  (import x/codec/bytes)
  (def %br-a (Bytes random 32))
  (def %br-b (Bytes random 32))
  (write (list (Bytes length %br-a) (Bytes same? %br-a %br-b))))
```
---
    (32 #f)

### of-file reads every byte of a file, past its NULs, where read-all's length stops

A Standard MIDI File header: its first NUL is at byte 4.

```x
(do
  (import x/codec/bytes)
  (def %bf-tmp (File temp "/tmp/x-spec-bytes-of-file-"))
  (def %bf-r (Bytes of-hex "4d546864000000060001000201e0"))
  (File write (first %bf-tmp) (first %bf-r) 14)
  (File close (first %bf-tmp))
  (def %bf-got (Bytes of-file (rest %bf-tmp)))
  (def %bf-len (Str8 length (File read-all (rest %bf-tmp))))
  (File unlink (rest %bf-tmp))
  (write (list (Bytes length %bf-got) (Bytes hex %bf-got) %bf-len)))
```
---
    (14 "4d546864000000060001000201e0" 4)

### of-file reads a file larger than one read, and an empty one

```x
(do
  (import x/codec/bytes)
  (def %bg-tmp (File temp "/tmp/x-spec-bytes-of-file-big-"))
  (def %bg-r (Bytes join (Bytes zeros 70000) (Bytes of-hex "ff")))
  (File write (first %bg-tmp) (first %bg-r) 70001)
  (File close (first %bg-tmp))
  (def %bg-got (Bytes of-file (rest %bg-tmp)))
  (File write-all (rest %bg-tmp) "")
  (def %bg-none (Bytes of-file (rest %bg-tmp)))
  (File unlink (rest %bg-tmp))
  (write (list (Bytes length %bg-got) (Bytes ref %bg-got 69999) (Bytes ref %bg-got 70000)
               (Bytes length %bg-none)
               (guard (e (e label)) (Bytes of-file "/no/such/file")))))
```
---
    (70001 0 255 0 'io)

## writers

### put integers, regions and strings; patch a length after

```x
(do
  (import x/codec/bytes)
  (def %bw (Bytes writer))
  (Bytes put-u8 %bw 22)
  (Bytes put-u16 %bw 771)
  (Bytes put-u16 %bw 0)
  (Bytes put-u24 %bw 1)
  (Bytes put-u32 %bw 16909060)
  (Bytes put %bw (Bytes of-hex "0000"))
  (Bytes put %bw "hi")
  (Bytes patch-u16 %bw 3 (- (Bytes size %bw) 5))
  (write (list (Bytes size %bw) (Bytes hex (Bytes written %bw)))))
```
---
    (16 "160303000b0000010102030400006869")

### a writer grows past its first buffer

```x
(do
  (import x/codec/bytes)
  (def %bg (Bytes writer))
  ((fn (self i) (unless (= i 1000) (do (Bytes put-u8 %bg (& i 255)) (self (+ i 1))))) 0)
  (def %bg-r (Bytes written %bg))
  (write (list (Bytes length %bg-r) (Bytes ref %bg-r 0) (Bytes ref %bg-r 256) (Bytes ref %bg-r 999))))
```
---
    (1000 0 0 231)

## readers

### get integers and regions; a field past the end is refused

```x
(do
  (import x/codec/bytes)
  (def %bd (Bytes reader (Bytes of-hex "1603030005000102030400ff")))
  (def %bd-type (Bytes get-u8 %bd))
  (def %bd-ver (Bytes get-u16 %bd))
  (def %bd-len (Bytes get-u16 %bd))
  (def %bd-body (Bytes get %bd %bd-len))
  (write (list %bd-type %bd-ver %bd-len (Bytes hex %bd-body) (Bytes left %bd)
               (Bytes get-u16 %bd)
               (guard (e (e msg)) (Bytes get-u8 %bd)))))
```
---
    (22 771 5 "0001020304" 2 255 "Bytes: a field runs past the end of its message")

### u24, u32 and rest

```x
(do
  (import x/codec/bytes)
  (def %b3 (Bytes reader (Bytes of-hex "01000000000102ffee00")))
  (write (list (Bytes get-u24 %b3) (Bytes get-u32 %b3) (Bytes hex (Bytes rest %b3)) (Bytes left %b3))))
```
---
    (65536 258 "ffee00" 0)

## searching

### find answers the first offset of the bytes, NULs included, or nil

```x
(do
  (import x/codec/bytes)
  (def %bf-hay (Bytes of-hex "00aa0011220011223300"))
  (write (list (Bytes find %bf-hay (Bytes of-hex "001122"))
               (Bytes find %bf-hay (Bytes of-hex "112233"))
               (Bytes find (Bytes sub %bf-hay 4 6) (Bytes of-hex "0011"))
               (Bytes find %bf-hay (Bytes of-hex "3344"))
               (Bytes find "hello, world" "world"))))
```
---
    (2 6 1 () 7)
