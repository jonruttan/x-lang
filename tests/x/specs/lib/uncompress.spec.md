# Uncompress: .Z in pure x-lang
# @weight 3

The decoder is checked against what macOS's `compress` wrote, carried here in
hex, and against busybox 1.36.1's uncompress, whose output on each stream is
the expected value: its byte count and its CRC-32.  A stream that busybox
reads past 12 bits is built here, code by code, by `%uc-pack`, which lays
codes out as the decoder reads them.

## whole streams

### a short input

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-z (Bytes of-hex "1f9d9068cab061f34601"))
  (def %uc-r (Uncompress decode (first %uc-z) 0 (Bytes length %uc-z)))
  (write (list (Bytes hex (list (first %uc-r) 0 (first (rest %uc-r)))) (first (rest %uc-r)))))
```
---
    ("68656c6c6f0a" 6)

### a code that names the entry it makes

`aaaaaaaaaa` is codes 97, 257, 258 and 259: each the entry about to be made,
whose string is the one before with its own first byte after.

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-z (Bytes of-hex "1f9d9061020a1c08"))
  (def %uc-r (Uncompress decode (first %uc-z) 0 (Bytes length %uc-z)))
  (write (list (Bytes hex (list (first %uc-r) 0 (first (rest %uc-r)))) (first (rest %uc-r)))))
```
---
    ("61616161616161616161" 10)

### the header alone: nothing

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-z (Bytes of-hex "1f9d90"))
  (write (first (rest (Uncompress decode (first %uc-z) 0 (Bytes length %uc-z))))))
```
---
    0

### 9 bits at most: the table fills, and the width still grows to 10

`compress -b 9` of 1200 random letters.  With the table full, busybox and
compress both widen to 10 bits, since the last entry the width holds is
taken from 9 bits rather than from the most entries.

```x
(do (import x/codec/uncompress) (import x/codec/bytes) (import x/codec/crc32)
  (def %uc-z (Bytes of-hex "1f9d896dcab01153264f1a387af4989153668d183274c4bc4953064d18317ae0dc91c3068d9e3178d8b0a913e7cc1a3575d4dc492306259a8009cb983113672099396622d679a326cfc53662d2dc61d3268f1e3479c4846173a78c9d3774ee84019ac64d198467dc34150367641a3a3c8d9e915367cc9b3a6bf20c9dd3c64c9a3c6bf4c439eb868e503565e6d49963e70c9d3c74c88429e8468c1c376336c2a9e956ce1b376ae4cc413c868d9e3973d9bc7973724d9c3c6ec8a49923260ecd3b08d78c7133964e9d3b68e48c9989068f443866e0a8c1e3060f9c3a78d6d85973e7cd1d356de4c0aed3866f993265d92cd483c74cd23876838b19a3e68c9a3574ca702dbb26cd1a36e6d9041ed3668d9b3416d198012974cd1a8469de349fa3270f9b31756856861e76a8e1c61c729021061b02c5e1061b72e8315c1c778c01d119b9b9c1591e6abc31461d619801d11c6f1846471b64b4c1061c6f8c114675679051471ecf15568668695c76de1973a09115747ff9c4861b7250a4861d668421871a738ca1471863d0b15019139141061c78a86146196a5475c76571a011941888c1514646621c17871b76e841061c61a091951a6ac4c197196ad001471e78a021c61cdca90112195dcdc11d466aa915075b76e497d51d64e451c61d63a061877916957106746d08659e1b769821061e7a94e1861b6b3424501b6f9451921d618497d11b68a801c71b665057c71976b487c61873e024875c70d891c618f78116c61b06cdc6461875bc14c65ed21d960619771c77875ec0e931581e7648a7c61b64e4d1501d7084f1061a62a885871c67bce4861e76b4a1067f7a1c56861e758c059c184ab5815b1b6384b186750fc181c61c6ae891c65779bc9107590e8dc1914f6b9861c71873b061471e713c97d41a784c065a1c35c991074d7e1134921ab3ad11861c64b8c15a1b68c081c75875b821991965e821861d6df056c61d0f85e1461b78e0f186520ee905981e71d5d1121bc83dd5861be8c121871975d865471a660846d64775d801871d7cc561071d7a8471871e74e8d15e1e6f7047061e73a471c61993a191c6196d8c81c618639151571c6a8c24061b70a421587f6fc471991de175a4874075d031c61a7298941c1a629871c61bcad521066069d831c71b936964d21c7058644718f7c1319b1b7604754742620c47471c69e061471d74c8411d1b705cb55b191799a1061a62b821871973cc81871c701845071aee91f4981e646c26471e6ac4a1c71962e8d59c1c6990114718bbc166c7762ed9119e5de09576d61b78e871865319cd15071c72b4a10772ac91210678eed525de5520d911c71a683057071963a0f186687994e1c64c79bc31061d38b101075451b965d745c1b9a1c71d75c8671e4a6198419d1d6c9c1447186f28a7c61b6c9471861d669c81c61a78ccf1c61c72e091461bfa6d04d77b718831941e6f9861075f79947186196ca841c71c70d845061a13c181c61d6de871071d783c17461cb1b961df1a2699d15e196ed45107196ec0d1d6197674a4871d791804c71964e481471a76a821466e07bde6461c7a1935871c669c71871d56bdb15050f295d5865d62d4a6971e"))
  (def %uc-r (Uncompress decode (first %uc-z) 0 (Bytes length %uc-z)))
  (write (list (first (rest %uc-r)) (Crc32 of (first %uc-r) 0 (first (rest %uc-r))))))
```
---
    (1200 3033572758)

### the same cut in half: the codes that fit, and no complaint

The stream has no end of its own, so busybox writes what the codes there
decode to.

```x
(do (import x/codec/uncompress) (import x/codec/bytes) (import x/codec/crc32)
  (def %uc-z (Bytes of-hex "1f9d896dcab01153264f1a387af4989153668d183274c4bc4953064d18317ae0dc91c3068d9e3178d8b0a913e7cc1a3575d4dc492306259a8009cb983113672099396622d679a326cfc53662d2dc61d3268f1e3479c4846173a78c9d3774ee84019ac64d198467dc34150367641a3a3c8d9e915367cc9b3a6bf20c9dd3c64c9a3c6bf4c439eb868e503565e6d49963e70c9d3c74c88429e8468c1c376336c2a9e956ce1b376ae4cc413c868d9e3973d9bc7973724d9c3c6ec8a49923260ecd3b08d78c7133964e9d3b68e48c9989068f443866e0a8c1e3060f9c3a78d6d85973e7cd1d356de4c0aed3866f993265d92cd483c74cd23876838b19a3e68c9a3574ca702dbb26cd1a36e6d9041ed3668d9b3416d198012974cd1a8469de349fa3270f9b31756856861e76a8e1c61c729021061b02c5e1061b72e8315c1c778c01d119b9b9c1591e6abc31461d619801d11c6f1846471b64b4c1061c6f8c114675679051471ecf15568668695c76de1973a09115747ff9c4861b7250a4861d668421871a738ca1471863d0b15019139141061c78a86146196a5475c76571a011941888c1514646621c17871b76e841061c61a091951a6ac4c197196ad001471e78a021c61cdca90112195dcdc11d466aa915075b76e497d51d64e451c61d63a061877916957106746d08659e1b769821061e7a94e1861b6b3424501b6f9451921d618497d11b68a801c71b665057c71976b487c61873e024875c70d891c618f78116c61b06cdc6461875bc14c65ed21d960619771c77875ec0e931581e7648a7c61b64e4d1501d7084f1061a62a885871c67bce4861e76b4a1067f7a1c56861e758c059c184ab5815b1b6384b186750fc181c61c6ae891c65779bc9107590e8dc1914f6b9861c71873b061471e713c97d41a784c065a1c35c991074d7e1134921ab3ad11861c64b8c15a1b68c081c75875b821991965e821861d6df056c61d0f85e1461b78e0f186520ee905981e71d5d1121bc83dd5861be8c121871975d865471a660846d64775d801871d7cc561071d7a8471871e74e8d15e1e6f7047061e73a471c61993a191c6196d8c81c618639151571c6a8c24061b70a421587f6fc471991de175a4874075d031c61a7298941c1a629871c61bcad521066069d831c71b936964d21c7058644718f7c1319b1b7604754742620c47471c69e061471d74c8411d1b705cb55b191799a1061a62b821871973cc81871c701845071aee91f4981e646c26471e6ac4a1c71962e8d59c1c6990114718bbc166c7762ed9119e5de09576d61b78e871865319cd15071c72b4a10772ac91210678eed525de5520d911c71a683057071963a0f186687994e1c64c79bc31061d38b101075451b965d745c1b9a1c71d75c8671e4a6198419d1d6c9c1447186f28a7c61b6c9471861d669c81c61a78ccf1c61c72e091461bfa6d04d77b718831941e6f9861075f79947186196ca841c71c70d845061a13c181c61d6de871071d783c17461cb1b961df1a2699d15e196ed45107196ec0d1d6197674a4871d791804c71964e481471a76a821466e07bde6461c7a1935871c669c71871d56bdb15050f295d5865d62d4a6971e"))
  (def %uc-r (Uncompress decode (first %uc-z) 0 575))
  (write (list (first (rest %uc-r)) (Crc32 of (first %uc-r) 0 (first (rest %uc-r))))))
```
---
    (592 4051228769)

### without block mode, code 256 is an entry

`three.Z` with block mode cleared: its codes mean other strings, and busybox
reads them so.

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-z (Bytes of-hex "1f9d106fdc945140e7ce1b8268e4941908"))
  (def %uc-r (Uncompress decode (first %uc-z) 0 (Bytes length %uc-z)))
  (display (Bytes hex (list (first %uc-r) 0 (first (rest %uc-r))))))
```
---
    6f6e650a74776f74776872650a74

## fed a piece at a time

### a byte at a time, as a whole

```x
(do (import x/codec/uncompress) (import x/codec/bytes) (import x/codec/crc32)
  (def %uc-z (Bytes of-hex "1f9d896dcab01153264f1a387af4989153668d183274c4bc4953064d18317ae0dc91c3068d9e3178d8b0a913e7cc1a3575d4dc492306259a8009cb983113672099396622d679a326cfc53662d2dc61d3268f1e3479c4846173a78c9d3774ee84019ac64d198467dc34150367641a3a3c8d9e915367cc9b3a6bf20c9dd3c64c9a3c6bf4c439eb868e503565e6d49963e70c9d3c74c88429e8468c1c376336c2a9e956ce1b376ae4cc413c868d9e3973d9bc7973724d9c3c6ec8a49923260ecd3b08d78c7133964e9d3b68e48c9989068f443866e0a8c1e3060f9c3a78d6d85973e7cd1d356de4c0aed3866f993265d92cd483c74cd23876838b19a3e68c9a3574ca702dbb26cd1a36e6d9041ed3668d9b3416d198012974cd1a8469de349fa3270f9b31756856861e76a8e1c61c729021061b02c5e1061b72e8315c1c778c01d119b9b9c1591e6abc31461d619801d11c6f1846471b64b4c1061c6f8c114675679051471ecf15568668695c76de1973a09115747ff9c4861b7250a4861d668421871a738ca1471863d0b15019139141061c78a86146196a5475c76571a011941888c1514646621c17871b76e841061c61a091951a6ac4c197196ad001471e78a021c61cdca90112195dcdc11d466aa915075b76e497d51d64e451c61d63a061877916957106746d08659e1b769821061e7a94e1861b6b3424501b6f9451921d618497d11b68a801c71b665057c71976b487c61873e024875c70d891c618f78116c61b06cdc6461875bc14c65ed21d960619771c77875ec0e931581e7648a7c61b64e4d1501d7084f1061a62a885871c67bce4861e76b4a1067f7a1c56861e758c059c184ab5815b1b6384b186750fc181c61c6ae891c65779bc9107590e8dc1914f6b9861c71873b061471e713c97d41a784c065a1c35c991074d7e1134921ab3ad11861c64b8c15a1b68c081c75875b821991965e821861d6df056c61d0f85e1461b78e0f186520ee905981e71d5d1121bc83dd5861be8c121871975d865471a660846d64775d801871d7cc561071d7a8471871e74e8d15e1e6f7047061e73a471c61993a191c6196d8c81c618639151571c6a8c24061b70a421587f6fc471991de175a4874075d031c61a7298941c1a629871c61bcad521066069d831c71b936964d21c7058644718f7c1319b1b7604754742620c47471c69e061471d74c8411d1b705cb55b191799a1061a62b821871973cc81871c701845071aee91f4981e646c26471e6ac4a1c71962e8d59c1c6990114718bbc166c7762ed9119e5de09576d61b78e871865319cd15071c72b4a10772ac91210678eed525de5520d911c71a683057071963a0f186687994e1c64c79bc31061d38b101075451b965d745c1b9a1c71d75c8671e4a6198419d1d6c9c1447186f28a7c61b6c9471861d669c81c61a78ccf1c61c72e091461bfa6d04d77b718831941e6f9861075f79947186196ca841c71c70d845061a13c181c61d6de871071d783c17461cb1b961df1a2699d15e196ed45107196ec0d1d6197674a4871d791804c71964e481471a76a821466e07bde6461c7a1935871c669c71871d56bdb15050f295d5865d62d4a6971e"))
  (def %uc-s (Uncompress stream))
  (def %uc-t ((fn (self i n crc)
      (if (< i (Bytes length %uc-z))
        (let ((r (Uncompress feed %uc-s (first %uc-z) i 1)))
          (self (+ i 1) (+ n (first (rest r))) (Crc32 update crc (first r) 0 (first (rest r)))))
        (list n crc)))
    0 0 0))
  (Uncompress finish %uc-s)
  (write (list %uc-t (Uncompress done? %uc-s))))
```
---
    ((1200 3033572758) #t)

### past 12 bits to 16, the table full, then a CLEAR back to 9

65580 codes, each a byte, `i % 256`; then a CLEAR; then 800 more.  The table
fills at 65536 entries, so the last 300 before the CLEAR are 16 bits wide.
Each widening and the CLEAR pass over the rest of a group of eight codes.

```x
(do (import x/codec/uncompress) (import x/codec/crc32)
  (import x/core/doors int& int+ int- int< int<< int= int>> int| obj-ref obj-set! ptr-set! str->ptr str-make)
  (import x/type/vector)
  (def %uc-pack (fn (_ codes maxbits)
    (def buf (str-make 140000))
    (def p (str->ptr buf))
    ; the bits held, how many, the bytes written, the width, the last entry
    ; it holds, the next entry, the codes at this width, the first code yet
    (def st (Vector make 8 0))
    (def put (fn (_ v n)
      (do (obj-set! st 1 (int| (obj-ref st 1) (int<< v (obj-ref st 2))))
          (obj-set! st 2 (int+ (obj-ref st 2) n))
          ((fn (self) (unless (int< (obj-ref st 2) 8)
            (do (ptr-set! p (obj-ref st 3) (int& (obj-ref st 1) 255) 1) (obj-set! st 3 (int+ 1 (obj-ref st 3)))
                (obj-set! st 1 (int>> (obj-ref st 1) 8)) (obj-set! st 2 (int- (obj-ref st 2) 8)) (self))))))))
    (def pad (fn (_) (do ((fn (self k) (when (int< 0 k) (do (put 0 (obj-ref st 4)) (self (int- k 1))))) (int& (int- 8 (int& (obj-ref st 7) 7)) 7)) (obj-set! st 7 0))))
    (def width (fn (_ n) (do (obj-set! st 4 n) (obj-set! st 5 (if (int= n maxbits) (int<< 1 maxbits) (int- (int<< 1 n) 1))))))
    (ptr-set! p 0 31 1) (ptr-set! p 1 157 1) (ptr-set! p 2 (int| maxbits 128) 1)
    (obj-set! st 3 3) (width 9) (obj-set! st 5 511) (obj-set! st 6 257) (obj-set! st 8 #t)
    ((fn (self l)
       (unless (null? l)
         (do (when (int< (obj-ref st 5) (obj-ref st 6)) (do (pad) (width (int+ (obj-ref st 4) 1))))
             (put (first l) (obj-ref st 4))
             (obj-set! st 7 (int+ 1 (obj-ref st 7)))
             (match
               ((obj-ref st 8) (obj-set! st 8 #f))
               ((int= (first l) 256) (do (obj-set! st 6 256) (pad) (width 9) (obj-set! st 5 511)))
               ((int< (obj-ref st 6) (int<< 1 maxbits)) (obj-set! st 6 (int+ 1 (obj-ref st 6))))
               (#t ()))
             (when (int= 0 (int& (obj-ref st 7) 1023)) (Heap collect))
             (self (rest l)))))
     codes)
    (when (int< 0 (obj-ref st 2)) (do (ptr-set! p (obj-ref st 3) (int& (obj-ref st 1) 255) 1) (obj-set! st 3 (int+ 1 (obj-ref st 3)))))
    (list buf (obj-ref st 3))))
  (def %uc-bytes (fn (_ a b) ((fn (self i acc) (if (int< i a) acc (self (int- i 1) (pair (int& i 255) acc)))) (int- b 1) ())))
  (def %uc-z (%uc-pack (List append (%uc-bytes 0 65580) (list 256) (%uc-bytes 0 800)) 16))
  (Heap collect)
  (def %uc-s (Uncompress stream))
  (def %uc-t ((fn (self i n crc)
      (if (int< i (first (rest %uc-z)))
        (let ((k (if (int< (int- (first (rest %uc-z)) i) 512) (int- (first (rest %uc-z)) i) 512)))
          (let ((r (Uncompress feed %uc-s (first %uc-z) i k)))
            (let ((c (Crc32 update crc (first r) 0 (first (rest r)))))
              (do (Heap collect) (self (int+ i k) (int+ n (first (rest r))) c)))))
        (list n crc)))
    0 0 0))
  (Uncompress finish %uc-s)
  (write (list (first (rest %uc-z)) %uc-t)))
```
---
    (124239 (66380 1944705091))

## malformed streams

Each raises a label `'value` whose data holds `(compress . KIND)` and, for a
fed stream, `(out OUT N)`: what the call decoded before the code that
failed.  The message is busybox's where busybox has one.

### input that does not start 1f 9d, and none at all

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-kind (fn (_ hex)
    (let ((z (Bytes of-hex hex)) (s (Uncompress stream)))
      (guard (e (list (e msg) (rest (first (e data)))))
        (do (Uncompress feed s (first z) 0 (Bytes length z)) (Uncompress finish s))))))
  (write (list (%uc-kind "706c61696e") (%uc-kind ""))))
```
---
    (("Uncompress: invalid magic" 'magic) ("Uncompress: invalid magic" 'magic))

### a header cut short, and more than 16 bits

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-kind (fn (_ hex)
    (let ((z (Bytes of-hex hex)) (s (Uncompress stream)))
      (guard (e (list (e msg) (rest (first (e data)))))
        (do (Uncompress feed s (first z) 0 (Bytes length z)) (Uncompress finish s))))))
  (write (list (%uc-kind "1f9d") (%uc-kind "1f9d916100"))))
```
---
    (("Uncompress: short read" 'short) ("Uncompress: compressed with 17 bits, can only handle 16 bits" 'bits))

### a first code that is not a byte, and a code past the next entry

The second is 97 and then 300, which no entry yet names: the raise carries
the `a` decoded before it.

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-kind (fn (_ hex)
    (let ((z (Bytes of-hex hex)) (s (Uncompress stream)))
      (guard (e (list (rest (first (e data))) (first (rest (rest (first (rest (e data))))))))
        (do (Uncompress feed s (first z) 0 (Bytes length z)) (Uncompress finish s))))))
  (write (list (%uc-kind "1f9d902c01") (%uc-kind "1f9d90615802"))))
```
---
    (('first 0) ('undefined 1))

### a stream gone bad is over

```x
(do (import x/codec/uncompress) (import x/codec/bytes)
  (def %uc-z (Bytes of-hex "1f9d902c01"))
  (def %uc-s (Uncompress stream))
  (guard (e ()) (Uncompress feed %uc-s (first %uc-z) 0 (Bytes length %uc-z)))
  (write (list (Uncompress done? %uc-s) (first (rest (Uncompress feed %uc-s (first %uc-z) 0 (Bytes length %uc-z)))))))
```
---
    (#t 0)
