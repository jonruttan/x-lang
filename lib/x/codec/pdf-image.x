; pdf-image.x -- an image file as a PDF carries it.
;
; (pdf-image FILE) answers what a PDF holds to show the image file FILE, a
; region (BUF START LEN): its width and height in pixels and its streams,
; as (W H STREAMS), or nil when FILE is no image read here or a malformed
; one.  Each stream is (DICTIONARY REGION): the entries of its dictionary
; as text, all but the /Length, and its bytes.  The first is the image
; XObject (ISO 32000-1, 8.9.5).  The second, when there is one, is its soft
; mask, and the writer that numbers the objects adds the image's /SMask.
;
; A JPEG is its bytes as they are, which DCTDecode reads: a Huffman-coded
; frame, baseline, extended or progressive, of 8-bit samples, grey or
; colour.  A PNG's compressed rows are carried as they are when FlateDecode
; with the PNG predictors reads them so: not interlaced, grey or colour of
; 8 bits a sample or fewer, or a palette, with no alpha and no tRNS.  Any
; other PNG, and a GIF, is decoded, its colours compressed, and its alphas
; a soft mask when any is not opaque.
(module x/codec/pdf-image)
(import x/type/class)
(import x/core/list)
(import x/codec/bytes)

(import x/core/doors int& int* int+ int- int->ptr int/ int< int= ptr->int ptr-ref ptr-set! str->ptr str-make)

(def %pi-u8 (fn (_ p i) (int& (ptr-ref p i 1) 255)))
(def %pi-step (fn (_ p k) (int->ptr (int+ (ptr->int p) k))))
; Whether the region R begins with the bytes BS.
(def %pi-led?
  (fn (_ r bs)
    (match ((int< (List ref 2 r) (List length bs)) #f)
           (#t ((fn (self i l) (match ((null? l) #t) ((int= (Bytes ref r i) (first l)) (self (int+ i 1) (rest l))) (#t #f))) 0 bs)))))
; An image XObject's dictionary, but for its length.
(def %pi-image
  (fn (_ w h space bits more)
    (Str8 append "/Type/XObject/Subtype/Image/Width " (Str8 str w) "/Height " (Str8 str h)
                 "/ColorSpace" space "/BitsPerComponent " (Str8 str bits) more)))
; A JPEG as its bytes: a Huffman-coded frame, baseline, extended or
; progressive, of 8-bit samples, grey or colour.  Any other is nil.
(def %pi-jpeg
  (fn (_ r)
    (import x/codec/jpeg)
    (def fr (Jpeg frame (first r) (List ref 1 r) (List ref 2 r)))
    (def n (List ref 2 fr))
    (match ((not (List includes? (List ref 4 fr) (list 192 193 194))) ())
           ((not (int= (List ref 3 fr) 8)) ())
           ((not (List includes? n (list 1 3))) ())
           (#t (list (first fr) (List ref 1 fr)
                     (list (list (%pi-image (first fr) (List ref 1 fr) (match ((int= n 1) "/DeviceGray") (#t "/DeviceRGB")) 8 "/Filter/DCTDecode")
                                 r)))))))
; Decoded pixels, (W H RGBA): their colours, and their alphas when any is
; not opaque, each compressed.
(def %pi-pixels
  (fn (_ d)
    (import x/codec/deflate)
    (def w (first d))
    (def h (List ref 1 d))
    (def n (int* w h))
    (def rgb (str-make (int* 3 n)))
    (def alpha (str-make n))
    (def opaque?
      ((fn (self i p q a all?)
         (match ((int< i n)
                  (do (ptr-set! q 0 (ptr-ref p 0 1) 1)
                      (ptr-set! q 1 (ptr-ref p 1 1) 1)
                      (ptr-set! q 2 (ptr-ref p 2 1) 1)
                      (ptr-set! a 0 (ptr-ref p 3 1) 1)
                      (self (int+ i 1) (%pi-step p 4) (%pi-step q 3) (%pi-step a 1) (match (all? (int= (%pi-u8 p 3) 255)) (#t #f)))))
                (#t all?)))
       0 (str->ptr (List ref 2 d)) (str->ptr rgb) (str->ptr alpha) #t))
    (def zipped (fn (_ s len) ((fn (_ z) (list (first z) 0 (first (rest z)))) (Deflate zlib s 0 len))))
    (list w h
          (pair (list (%pi-image w h "/DeviceRGB" 8 "/Filter/FlateDecode") (zipped rgb (int* 3 n)))
                (match (opaque? ()) (#t (list (list (%pi-image w h "/DeviceGray" 8 "/Filter/FlateDecode") (zipped alpha n)))))))))
; A PNG's compressed rows as they are: not interlaced, grey or colour of 8
; bits a sample or fewer, or a palette, with no alpha and no tRNS.  Any
; other PNG is decoded.
(def %pi-png
  (fn (_ r)
    (import x/codec/png)
    (def parts (Png parts (first r) (List ref 1 r) (List ref 2 r)))
    (def hd (first parts))
    (def w (first hd))
    (def depth (List ref 2 hd))
    (def ct (List ref 3 hd))
    (def plte (List ref 1 parts))
    (def entries (int/ (match ((null? plte) 0) (#t (List ref 2 plte))) 3))
    (match ((match ((int= (List ref 4 hd) 1) #t) ((not (null? (List ref 2 parts))) #t) ((int< 8 depth) #t) (#t (List includes? ct (list 4 6))))
             (%pi-pixels (Png decode (first r) (List ref 1 r) (List ref 2 r))))
           (#t (list w (List ref 1 hd)
                     (list (list (%pi-image w (List ref 1 hd)
                                   (match ((int= ct 0) "/DeviceGray") ((int= ct 2) "/DeviceRGB")
                                          (#t (Str8 append "[/Indexed/DeviceRGB " (Str8 str (int- entries 1)) "<" (Bytes hex (Bytes sub plte 0 (int* 3 entries))) ">]")))
                                   depth
                                   (Str8 append "/Filter/FlateDecode/DecodeParms<</Predictor 15/Colors " (match ((int= ct 2) "3") (#t "1"))
                                                "/BitsPerComponent " (Str8 str depth) "/Columns " (Str8 str w) ">>"))
                                 (List ref 3 parts))))))))
(def %pi-gif
  (fn (_ r)
    (import x/codec/gif)
    (%pi-pixels (Gif decode (first r) (List ref 1 r) (List ref 2 r)))))

(def pdf-image
  (fn (_ r)
    (guard (e (match ((eq? (Err label e) (lit value)) ()) (#t (error e))))
      (match ((%pi-led? r (list 255 216)) (%pi-jpeg r))
             ((%pi-led? r (list 137 80 78 71 13 10 26 10)) (%pi-png r))
             ((%pi-led? r (list 71 73 70 56)) (%pi-gif r))
             (#t ())))))

(doc (provide x/codec/pdf-image pdf-image)
  (example "(do (import x/codec/pdf-image pdf-image) (import x/codec/bytes) (def im (pdf-image (Bytes of-hex \"89504e470d0a1a0a0000000d49484452000000020000000108020000007b40e8dd0000000f4944415408d763f8cfc0c0f09f010007ff01ff09a29f170000000049454e44ae426082\"))) (list (first im) (List ref 1 im) (List length (List ref 2 im)) (Bytes hex (List ref 1 (first (List ref 2 im))))))" "(2 1 1 \"08d763f8cfc0c0f09f010007ff01ff\")")
  (note "A CMYK or arithmetic-coded JPEG answers nil.")
  (see PdfWrite Png Jpeg Gif)
  "The image XObject that shows an image file, a JPEG, PNG or GIF, in a PDF: (pdf-image FILE), FILE a region (BUF START LEN), answers (W H STREAMS), each stream its dictionary's entries but /Length and a region of its bytes, the image and then, when it has one, its soft mask; nil when the file is no such image or is malformed.")
