# Snappy: the raw block format in pure x-lang
# @weight 3

Each case decompresses a block built by hand outside x-lang, with Python's
`struct`, and compares the output with the bytes it was built from; a
reference decoder in the same script checked every vector first.  The
extended literal lengths are given small values: the format reads them
the same whatever their size.  `%sn-region` puts a byte list into a byte
region and `%sn-bytes` reads one back.

## blocks

### a literal, its length in the tag

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 5 16 104 101 108 108 111))
  (def %sn-want (list 104 101 108 108 111))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 5 7)

### a literal, its length in one byte after the tag (60)

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 64 240 63 3 10 17 24 31 38 45 52 59 66 73 80 87 94 101 108
    115 122 129 136 143 150 157 164 171 178 185 192 199 206 213 220 227 234
    241 248 255 6 13 20 27 34 41 48 55 62 69 76 83 90 97 104 111 118 125 132
    139 146 153 160 167 174 181 188))
  (def %sn-want (list 3 10 17 24 31 38 45 52 59 66 73 80 87 94 101 108 115 122
    129 136 143 150 157 164 171 178 185 192 199 206 213 220 227 234 241 248
    255 6 13 20 27 34 41 48 55 62 69 76 83 90 97 104 111 118 125 132 139 146
    153 160 167 174 181 188))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 64 67)

### a literal, its length in two bytes (61); a 1-byte-offset copy reaching past 255

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 136 2 244 3 1 5 16 27 38 49 60 71 82 93 104 115 126 137
    148 159 170 181 192 203 214 225 236 247 2 13 24 35 46 57 68 79 90 101
    112 123 134 145 156 167 178 189 200 211 222 233 244 255 10 21 32 43 54
    65 76 87 98 109 120 131 142 153 164 175 186 197 208 219 230 241 252 7 18
    29 40 51 62 73 84 95 106 117 128 139 150 161 172 183 194 205 216 227 238
    249 4 15 26 37 48 59 70 81 92 103 114 125 136 147 158 169 180 191 202
    213 224 235 246 1 12 23 34 45 56 67 78 89 100 111 122 133 144 155 166
    177 188 199 210 221 232 243 254 9 20 31 42 53 64 75 86 97 108 119 130
    141 152 163 174 185 196 207 218 229 240 251 6 17 28 39 50 61 72 83 94
    105 116 127 138 149 160 171 182 193 204 215 226 237 248 3 14 25 36 47 58
    69 80 91 102 113 124 135 146 157 168 179 190 201 212 223 234 245 0 11 22
    33 44 55 66 77 88 99 110 121 132 143 154 165 176 187 198 209 220 231 242
    253 8 19 30 41 52 63 74 85 96 107 118 129 140 151 162 173 184 195 206
    217 228 239 250 5 16 27 38 33 1))
  (def %sn-want (list 5 16 27 38 49 60 71 82 93 104 115 126 137 148 159 170
    181 192 203 214 225 236 247 2 13 24 35 46 57 68 79 90 101 112 123 134
    145 156 167 178 189 200 211 222 233 244 255 10 21 32 43 54 65 76 87 98
    109 120 131 142 153 164 175 186 197 208 219 230 241 252 7 18 29 40 51 62
    73 84 95 106 117 128 139 150 161 172 183 194 205 216 227 238 249 4 15 26
    37 48 59 70 81 92 103 114 125 136 147 158 169 180 191 202 213 224 235
    246 1 12 23 34 45 56 67 78 89 100 111 122 133 144 155 166 177 188 199
    210 221 232 243 254 9 20 31 42 53 64 75 86 97 108 119 130 141 152 163
    174 185 196 207 218 229 240 251 6 17 28 39 50 61 72 83 94 105 116 127
    138 149 160 171 182 193 204 215 226 237 248 3 14 25 36 47 58 69 80 91
    102 113 124 135 146 157 168 179 190 201 212 223 234 245 0 11 22 33 44 55
    66 77 88 99 110 121 132 143 154 165 176 187 198 209 220 231 242 253 8 19
    30 41 52 63 74 85 96 107 118 129 140 151 162 173 184 195 206 217 228 239
    250 5 16 27 38 38 49 60 71))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 264 267)

### a literal, its length in three bytes (62)

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 6 248 5 0 0 1 14 27 40 53 66))
  (def %sn-want (list 1 14 27 40 53 66))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 6 11)

### a literal, its length in four bytes (63)

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 7 252 6 0 0 0 2 19 36 53 70 87 104))
  (def %sn-want (list 2 19 36 53 70 87 104))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 7 13)

### a copy with a 1-byte offset

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 12 12 97 98 99 100 17 4))
  (def %sn-want (list 97 98 99 100 97 98 99 100 97 98 99 100))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 12 8)

### a copy with a 2-byte offset

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 9 8 120 121 122 22 3 0))
  (def %sn-want (list 120 121 122 120 121 122 120 121 122))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 9 8)

### a copy with a 4-byte offset

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 6 4 112 113 15 2 0 0 0))
  (def %sn-want (list 112 113 112 113 112 113))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 6 9)

### an overlapping copy: a run one byte back

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 10 0 97 21 1))
  (def %sn-want (list 97 97 97 97 97 97 97 97 97 97))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 10 5)

### an overlapping copy: a pair repeated

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 42 4 97 98 158 2 0))
  (def %sn-want (list 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97
    98 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97 98 97 98))
  (def %sn-r (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))
  (write (list (equal? (%sn-bytes (first %sn-r) (first (rest %sn-r))) %sn-want)
               (first (rest %sn-r)) (first (rest (rest %sn-r))))))
```
---
    (#t 42 7)

### an empty block: a declared length of 0

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-r (Snappy decode (%sn-region (list 0)) 0 1))
  (write (rest %sn-r)))
```
---
    (0 1)

## malformed blocks

### a copy offset of 0

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 8 12 97 98 99 100 1 0))
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: a copy offset of 0")

### a copy offset before the start

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 8 12 97 98 99 100 14 5 0))
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: a copy offset before the start of the output")

### output longer than declared

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 3 12 97 98 99 100))
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: the output runs past the declared length")

### output shorter than declared

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 6 12 97 98 99 100))
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: the output is shorter than the declared length")

### the input ending inside a literal

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 5 16 97 98 99))
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: the input ends inside a literal")

### the input ending inside a copy's offset

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in (list 8 12 97 98 99 100 14 4))
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: the input ends inside an element")

### no input at all

```x
(do (import x/codec/snappy)
  (def %sn-region (fn (_ bs) (let ((r ((prim-ref (lit str) (lit make)) (+ 1 (List length bs)))))
    (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
      (do ((fn (self i l) (unless (null? l) (do ((prim-ref (lit ptr) (lit set!)) p i (first l) 1) (self (+ i 1) (rest l))))) 0 bs) r)))))
  (def %sn-bytes (fn (_ r n) (let ((p ((prim-ref (lit str) (lit ->ptr)) r)))
    ((fn (self i acc) (if (< i 0) acc (self (- i 1) (pair (& ((prim-ref (lit ptr) (lit ref)) p i 1) 255) acc)))) (- n 1) ()))))
  (def %sn-in ())
  (write (guard (e (list (Err label e) (e msg))) (Snappy decode (%sn-region %sn-in) 0 (List length %sn-in)))))
```
---
    ('value "Snappy: the input ends inside the declared length")

## the string form

### a block in a string literal, its length measured

```x
(do (import x/codec/snappy)
  (let ((d (Snappy decode "\x05\x10hello")))
    (write (list (Str8 sub 0 (first (rest d)) (first d)) (first (rest (rest d)))))))
```
---
    ("hello" 7)

## encoding

Each block below is what `Snappy encode` writes, checked against the input
by a reference decoder outside x-lang, and read back here by `Snappy decode`.

### nothing: a declared length of 0 and no elements

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes of-hex ""))
  (def %sn-c (Snappy encode (first %sn-in) 0 (Bytes length %sn-in)))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in)
               (first (rest %sn-c)) (Bytes hex (Bytes region (first %sn-c) 0 (first (rest %sn-c)))))))
```
---
    (#t 1 "00")

### a short input: one literal

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes of-hex "68656c6c6f"))
  (def %sn-c (Snappy encode (first %sn-in) 0 (Bytes length %sn-in)))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in)
               (first (rest %sn-c)) (Bytes hex (Bytes region (first %sn-c) 0 (first (rest %sn-c)))))))
```
---
    (#t 7 "051068656c6c6f")

### a run: one literal, then a copy one byte back

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes of-hex "6161616161616161616161616161616161616161"))
  (def %sn-c (Snappy encode (first %sn-in) 0 (Bytes length %sn-in)))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in)
               (first (rest %sn-c)) (Bytes hex (Bytes region (first %sn-c) 0 (first (rest %sn-c)))))))
```
---
    (#t 6 "1400614a0100")

### a long copy: split in pieces of 64, the last in the 1-byte-offset form

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes of-hex "6162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162616261626162"))
  (def %sn-c (Snappy encode (first %sn-in) 0 (Bytes length %sn-in)))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in)
               (first (rest %sn-c)) (Bytes hex (Bytes region (first %sn-c) 0 (first (rest %sn-c)))))))
```
---
    (#t 16 "c801046162fe0200fe0200fe02000902")

### a repeat 100 bytes back between two literals of the 60 form

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes of-hex "d7232b2e4146d5978920446ca35bc53b1b3e4843b131957b0d4fc4eb0ea4734bc72135d87ad8b859e6ef81149bb3ff9b082e512d4337bda368cb7a29a78c0d0478d6de5ecda9b9b9383c30cb49aa0ab2f5a49d2449f8b845161e737cc91740b0e5458674d7232b2e4146d5978920446ca35bc53b1b3e4843b131957b0d4fc4eb0ea4734bc72135d87ad8b859e6ef81149bb3ff9b082e512d4337bda368cb7a29a78c0d0478d6de5ecda9b9b9383c30cb49aa0ab2f5a49d2449f8b845161e737cc91740b0e5458674a6ec4042d27e070a83633c99c73ddd4e1204970f4f39ff48eb4455fa42c923f0f5c8d55bff2953a7d47708ad2a748f76a3c557d97e2fe6af9424a163746a3d329671ee6ab67dc4f4db8ba4d64a2dddf72fe50bb86b5119fd238c89000b93ca0344b40a87"))
  (def %sn-c (Snappy encode (first %sn-in) 0 (Bytes length %sn-in)))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in)
               (first (rest %sn-c)) (Bytes hex (Bytes region (first %sn-c) 0 (first (rest %sn-c)))))))
```
---
    (#t 212 "ac02f063d7232b2e4146d5978920446ca35bc53b1b3e4843b131957b0d4fc4eb0ea4734bc72135d87ad8b859e6ef81149bb3ff9b082e512d4337bda368cb7a29a78c0d0478d6de5ecda9b9b9383c30cb49aa0ab2f5a49d2449f8b845161e737cc91740b0e5458674fe64008e6400f063a6ec4042d27e070a83633c99c73ddd4e1204970f4f39ff48eb4455fa42c923f0f5c8d55bff2953a7d47708ad2a748f76a3c557d97e2fe6af9424a163746a3d329671ee6ab67dc4f4db8ba4d64a2dddf72fe50bb86b5119fd238c89000b93ca0344b40a87")

### text: literals and copies of both forms

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes of-hex "536e61707079206973206120636f6d7072657373696f6e20666f726d61743b20536e6170707920626c6f636b73206172652077686174205061727175657420706167657320686f6c642c20616e64205061727175657420706167657320617265207768617420536e6170707920626c6f636b7320686f6c642e"))
  (def %sn-c (Snappy encode (first %sn-in) 0 (Bytes length %sn-in)))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in)
               (first (rest %sn-c)) (Bytes hex (Bytes region (first %sn-c) 0 (first (rest %sn-c)))))))
```
---
    (#t 88 "797c536e61707079206973206120636f6d7072657373696f6e20666f726d61743b200d2098626c6f636b73206172652077686174205061727175657420706167657320686f6c642c20616e643a1800152f364600012f002e")

### an input of two pieces: 70000 zeros

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes zeros 70000))
  (def %sn-c (Snappy encode (first %sn-in) 0 70000))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in) (first (rest %sn-c)))))
```
---
    (#t 3289)

## collection inside the loops

Each loop collects every 4096 turns; these run past that many, so the
regions the loops write through their addresses are shown to stay put.

### an encode of more positions than one window

```x
(do (import x/codec/snappy) (import x/codec/bytes)
  (def %sn-in (Bytes random 5000))
  (def %sn-c (Snappy encode (first %sn-in) 0 5000))
  (def %sn-d (Snappy decode (first %sn-c) 0 (first (rest %sn-c))))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) %sn-in) (first (rest %sn-d)))))
```
---
    (#t 5000)

### a decode of more elements than one window

```x
(do (import x/codec/snappy) (import x/codec/bytes) (import x/sys/gc)
  (def %sn-w (Bytes writer))
  (def %sn-want (Bytes writer))
  ; 5000 as a varint, then 5000 literals of one byte each
  (Bytes put-u8 %sn-w 136)
  (Bytes put-u8 %sn-w 39)
  ((fn (self k)
     (when (< k 5000)
       (Bytes put-u16 %sn-w (& k 255))
       (Bytes put-u8 %sn-want (& k 255))
       (when (= (& k 1023) 1023) (Heap collect))
       (self (+ k 1))))
   0)
  (def %sn-in (Bytes written %sn-w))
  (def %sn-d (Snappy decode (first %sn-in) (first (rest %sn-in)) (Bytes length %sn-in)))
  (write (list (Bytes same? (Bytes region (first %sn-d) 0 (first (rest %sn-d))) (Bytes written %sn-want)) (first (rest %sn-d)))))
```
---
    (#t 5000)
