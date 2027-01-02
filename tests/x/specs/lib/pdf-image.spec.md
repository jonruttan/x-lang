# pdf-image
# @weight 1

`(pdf-image FILE)`: an image file as a PDF carries it, `(W H STREAMS)`. The
files are those of `pdf-write.spec.md`, whose pictures are checked there as
pages.

### a JPEG is its own bytes under DCTDecode, in no more than its dictionary

```x
(do (import x/codec/pdf-image pdf-image) (import x/codec/bytes)
  (def %pis-jpeg (Bytes of-hex "ffd8ffe000104a46494600010100000100010000ffdb004300100b0c0e0c0a100e0d0e1211101318281a181616183123251d283a333d3c3933383740485c4e404457453738506d51575f626768673e4d71797064785c656763ffc0000b080008000801011100ffc40014000100000000000000000000000000000005ffc40014100100000000000000000000000000000000ffda0008010100003f003dffd9"))
  (def %pis-j (pdf-image %pis-jpeg))
  (list (first %pis-j) (List ref 1 %pis-j) (List length (List ref 2 %pis-j))
        (first (first (List ref 2 %pis-j)))
        (Bytes same? (List ref 1 (first (List ref 2 %pis-j))) %pis-jpeg)))
```
---
    (8 8 1 "/Type/XObject/Subtype/Image/Width 8/Height 8/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/DCTDecode" #t)

### a PNG of colour is its compressed rows, read with the PNG predictors

```x
(do (import x/codec/pdf-image pdf-image) (import x/codec/bytes)
  (def %pis-p (pdf-image (Bytes of-hex "89504e470d0a1a0a0000000d49484452000000020000000108020000007b40e8dd0000000f4944415408d763f8cfc0c0f09f010007ff01ff09a29f170000000049454e44ae426082")))
  (list (first %pis-p) (List ref 1 %pis-p)
        (List map (fn (_ s) (list (first s) (Bytes hex (List ref 1 s)))) (List ref 2 %pis-p))))
```
---
    (2 1 (("/Type/XObject/Subtype/Image/Width 2/Height 1/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/FlateDecode/DecodeParms<</Predictor 15/Colors 3/BitsPerComponent 8/Columns 2>>" "08d763f8cfc0c0f09f010007ff01ff")))

### a GIF with a clear colour has a second stream, its soft mask

```x
(do (import x/codec/pdf-image pdf-image) (import x/codec/bytes)
  (def %pis-g (pdf-image (Bytes of-hex "4749463839610d000700f20000000000ff00000202fd5252adffffcfccec2600000000000021f90401000000002c000000000d00070000031d18aad00e65b1e76410185799356ddd401405619a643188686976829300003b")))
  (list (first %pis-g) (List ref 1 %pis-g) (List map first (List ref 2 %pis-g))))
```
---
    (13 7 ("/Type/XObject/Subtype/Image/Width 13/Height 7/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/FlateDecode" "/Type/XObject/Subtype/Image/Width 13/Height 7/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/FlateDecode"))

### a file that is no image, a CMYK JPEG and a PNG whose check fails are nil

```x
(do (import x/codec/pdf-image pdf-image) (import x/codec/bytes)
  (list (pdf-image (Bytes of "not an image")) (pdf-image (Bytes of ""))
        (pdf-image (Bytes of-hex "ffd8ffc0001408000800080401110002110003110004110000ffd9"))
        (pdf-image (Bytes of-hex "89504e470d0a1a0a0000000d494844520000000d000000070100000000fb0bfab70000000b4944415409d76360c0020000150001321d39600000000049454e44ae426082"))))
```
---
    (() () () ())
