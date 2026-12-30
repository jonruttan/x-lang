# Gif: GIF images decoded to RGBA
# @weight 2

The images were written by ImageMagick 7, most from one 13 x 7 picture, and
are carried here in hex.  Each case's expected value is the CRC-32 of the
RGBA ImageMagick gives for the file's first image flattened onto a
transparent screen (`magick 'F.gif[0]' -background none -flatten rgba:-`).
The local colour table case is the global one's file with its table moved
onto the image.

## images

### two pixels: the RGBA itself

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "47494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (2 1 1912420358)

### two pixels: black, then white

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "47494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b"))
  (Bytes hex (list (List ref 2 (Gif decode (first r) 0 (List ref 2 r))) 0 8)))
```
---
    "000000ffffffffff"

### a global colour table of eight

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "4749463839610d000700f20000ff0000e9e92c0202fd5252adfffffcffffa000ff0000000021f90400000000002c000000000d00070000031d08aad44e66b1e72410185799356ddd500481538ce43038e44974829300003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (13 7 480254059)

### a local colour table: the same pixels

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "4749463839610d00070072000021f90400000000002c000000000d00070082ff0000e9e92c0202fd5252adfffffcffffa000ff00000000031d08aad44e66b1e72410185799356ddd500481538ce43038e44974829300003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (13 7 480254059)

### interlaced: the four passes put back in order

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "4749463839610d000700f20000ff0000e9e92c0202fd5252adfffffcffffa000ff0000000021f90400000000002c000000000d00070040031d08aad44ee61141c528212c55a9cb453175ce0648e5d609689805c3e024003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (13 7 480254059)

### a transparent index is alpha 0

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "4749463839610d000700f20000000000ff00000202fd5252adffffcfccec2600000000000021f90401000000002c000000000d00070000031d18aad00e65b1e76410185799356ddd401405619a643188686976829300003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (13 7 768585561)

### an image smaller than the screen, at an offset: the rest alpha 0

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "4749463839610d000700f00000ff00000000ff21f90400000000002c0400020005000300000204840f8157003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (13 7 2344041112)

### an animation: its first frame, the application extension passed over

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "47494638396106000400f0000000800000000021ff0b4e45545343415045322e30030100000021f904000a0000002c0000000006000400000204848fa9570021f904000a0000002c0000000006000400808000800000000204848fa957003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (6 4 3460342060)

### 256 colours, 48 x 48: the code size grows to 12 bits and the table is cleared

```x
(do (import x/codec/gif) (import x/codec/bytes) (import x/codec/crc32)
  (def r (Bytes of-hex "47494638396130003000f700000f14112c13110c2f100e122b30122d272d215131114f0d3366221f0e5218347014304a2e116a2a1d69204f6e1051513153762b6e5e1b2d174e1130551d1d6a5a0b6d6a0b694c327671396c592551144d4c2e52510f70762a6364504954754e55716a57475572636767af3112ac18329b211ff10d13ec0f33ca3132dc2626b34d0eac76109552368c752ba46623d4510dee4f10d15233e26820b00f4fa72b51b50f6b8d3173ae2d708c1a5ecf3152d60f6fd1326bf52b6fea195fae5073af6c6d97635bf25152c66d4fea744bd55272eb5573da726cea65652eb2130c8e342cb9301ea02151950b4cb2094b8c2e64a42730d3162eef090ecf3120e61f46d33071cc2d76f02b5ee2170e8b520eb04d29b05615906c10b4732d97626d954e5190706f90736bb27755a25409d46b32f57324db5d50d3506cd34e4af25271f1506fcd714def7765d974918d30a2a11ed79408d08d26cfa430e8a51daef21289d430b3d12f94ef29aaf129a1d60ff1ce0df2db31f5ed33dbe218abb4719d9e5ed1ab52efaf4ad78b70f18c74e19c5f94d2749fe258d3d153e5e0652f1289322f8f0c09ac1029b720199f5330937012b35f1c9c144e93076b8e2c6c8f0951af2562a2504bb16e6cb1605f960c31ce150fea251edc4f10cf4f16ea6606e8612ade1074cf2e72cf3050f11376eb2556da7552f04d6ff05f5adbb6148e8e3499ae2f8baf18af9a1ea6f12996cf36b1f231b2de119c8b5397907093af6a8cba4cb49868accf5193f24f8fcb7091f755a7ee6eb3d763a89033c99e23e0ef2bd5d110edf10eedda27dd8e4bcdb150d1ba77cbab6aed9c65e6d14fd0ea4eede167dc08ae962bac8c0b8fb7299da46bb28c5fa0a32ad0a509edb61be29950ee956bf0ae5cd8a20b89d52e95d42eadc81190f23397ea2fade80cb2de4db1d3548dee70aeef639cd91be4e050f2e95adddfaeae90b18eb096afb09e9b9dcc908fcbb6ace59aa190cd918ed3ad88efb3a6e19fead186ccd3adf4cbb3d7eca3918fd48fb2efa9b1efa3a4d8f2b1cbd0b4f2ecaef6df92d4aff3cc9fdde0d0d3d0eed2cef6d0efd5e5eb21f90400000000002c00000000300030000008ff009dc50b7409182034e7ea45600105d9923e9772adf2458a8f2d72db242de1f382130867d636cc9246c50ab871fbdc6829d3c8c404427440150a4008c91b5a7af29d58142f020a540b8a157a92ef1b8367199819eae029419c3c7e94fc89d3a8cdae4ce534cc49e3c31a3a04e6203d48f28480174245bc39a895cac03e7433b4d84b73e7580758ec046968b1ce0b9203bf7449d314ed0221785654e4c8f2885db6748b8e318a022c1821163e76002346e41e0d67759088c856e8cd9f59e01af5e12549061d2ada223109e0ac59bc0a10447d83e282db163ab8b40d3281a719951d58c0b12160aa101d04309e2033e22b9a3167df6ea1d013074a3b0ad1feb8ffe3c58189bb4d880ea10ab048d1b616aa061972d1ae07336f6df6d5c0c40256a8107894908d1cde0440ce0318dc41862cb0845344282be551ca35e9a4d2c4369788d043086f78b54319422071413f788451063563a0520727c6b8c00f180ae423c72b81884301174fd443cf011634334013ed30108c496ee023053956e001823d9af023cc3761402149097c10c0ce340ed4b00525506ca04816c15443c021a2cc31c02595c4d0cd20e64c10c134fb70b08825d184b14b2e94cca003200894730b30172c70c131e020a1441499b85106372430e1409e0f5060cf25e364f04221b6d4314b55530cf2cb2fffa8f14c3cc240218f1b027ca04c1e3a28f1c411e340ff53c0379d74724032c8d07142307ee403032ad39ce30238fed0b04d2eaaac204326a0c8604b0d82dc834633d9649042250d6c73880827e4410235fd344342122d98634911f348d3c82835cca30536e25cc0c005b73cb10120c874a2ca3d0020e2883fe7bcf341010bacb308341bcc31042cb3a45386071234210c2495d401ca359d8853881adf4803c82e7938b043129e2443020c8720a18f0b039ca387044f98e048394260f08338066cc34b1ee1a4a0cc3de2f4400a27b1c8800c1f2b7cd14f1b8fa48245194e58620e229f18910f1e0e005306058a2880c63fc950f0cb21f0dc10c70bb4ec114534ce6451ca318108f047297da4e248321e905182131f9cff00472b7760b10c0c671450492dbf3450412c751040c2278d78434532eff0f2053491a843c73346300146107ab861082e1104f04a32a43c33c92924e8fc8f2155e030cc150f3cb3cf2171f8114128ee5043042b3cf0d2ca256f18b3c23225e832423d6850108421e7ec430c059a80c0030b458cd08d1f748812c933e1908104366700408e24631041c105b1f432401e93a8d0843938e07246292f50e2422bcce4a088311680442ebac10379a0820540f8462f20610457e0401b5be2c313acf108164023166d48c6103c408d163c4110239800225070086f30021bc50886186e1105425ca3006508053cf4a1821708c107e4c8c110dc91825538c21185f0c61ffff0700e7468820d500844222e618c59e8a0177b48c72ed4408a74bc01018d68411fde0007351c01190d8083079051087ecc0204a478412b58d1805cd40000b5b0c231dac08f66f0430e1ee80102b47000102401183668c7381250875d44e01f10400116acb18c0d24c21409c08018f8808e039ca212bca0871afac00c182c831ad8b0831fe6900e425802002ca0831322308f3850c21d4bb045063c41026c60620cfdd0872594b03a67e0c21956a8073b3a100e64006108cd608538d4710307e4611eaef0810cf2b1022e4c030ccfe0c3331271067438820779c860200431052bd022179a70032720d0096894e3057ff08614d691017c840306753801125ef1ff8e1a68421c9c18462928d188285483023118850d9c70063f7c00197d0047074490060214e000d278851f50600c76c8a21189c887249210897988010bdeb807108ca1076d3c83075ae8c0221220812cec430e9b80c010e480046134411cf31086268e108411d8e201efa04129b6a18917a4a01eac88823c96a0832f30031a0388473180508518e8e31e25f84121f6018e517ca1187dc0471f4e3180510c8107f978c12db8f10f2000801da0d0c10c6451007c9421111b48223834110f68e8e2078070c62a4050032370421fc3f082377cd08d34d0420de260c003f400847678c101c608870f76010e74ace20f2968801fde11820a804208ec08813c44808c6dff54e1103b20c63e7ef10367684015a15045172ac1006cf0c20c64d080017cd00a27f8c101c4c00126f2f0010340410295e04627985108681c430693784634a280801a6c421eb208853ecc90813bb08210f7f0c51eb8e08c07bcc0145e18c52d4ae1045e3c4101f8d844342cb088102c8015aa50c43f7841843da8c1032880040fb291030f60e30d6d58832b36f08c61a8c11e25f8030cd6e1092ec0211b109081343a918b03a80210b8288314be600b7088c31982b0c708047087279c030d47e84716a6658d2b30e30fdfa807017af1817428c0038618c621b2410b1814e2019db80329ded1844514a31217d8c23876d00b4044a2193110c12980f1a8776c03ff06ecb8c219d691877dc88014569046195e818a394c411ac3f8860f52a1837f942318a238872f82d18e7cc8200bda8005318651813b08211a5e48873b64f0883fe8031d4c40c730b4918c03704274e018c11674d0842ecc80036d0845185e50891df8200cb750c01624110e44306314eaf8c431a8e082dc15810dca70022e90b00607a0231ae738c7180e418175a8e01f34a807023816083e04420e4920c321d0e0094f58c11fb090c2219871856358a30460308523c0a18f56886317c028413848310271ac63a8e170c32fd6e0017150421a48b0c71200d1886c34c300e4b0c41412e180679422127bf8870c7c60eaeee983043a788037f4a08c5b9061044eff0047057e100e59284003e42803361880842b14811ade306930d2c0805534a21da6f0453d163007258822113ec0040d1880824f70e00b6d58821a5ac1870ccce000cb3080090a410c34ac0103a100c50fdaa18665d00300eb60831ec4c18a1590e11285b8843302600f32cc811abde8421d7af105298c83075018053cb4e08c2920601a1130c32012d08a4928e1038538033cd480813ad0e31b12a08123dcd00570a88201404006214461081fc0211e4b68071520e08b704441064128c4291e708d34f6c0045758813328400e4f38c20b9f58c50c9e810e3ad422059b20c11782a08e20a42307aa70c216a4b1071e34e106e310823ca081036130c2007f4046ff3b3011065f68c01fc01080356c60003e44660be85802247f010737c8021f15400418ee400d385023020fd00a7b80069fd006f8900c34700c41b00555e00a53500b5a9002ead00cafa00b4e8008bad00a50f00e98f00a259002d1900f5fb00485c00b2c900a0d30098cb00f4e10049e500e11400e6e300e5a8007ef400f22400401700917600f966009dc40059010049c00039df70a7f300afb7005557000e1d00564700e997002ca0002c7300cbb50057a300ae6500e39c00cfc2000d8f00974b00fc8300155200fb1600e8f1008a0a00d7bb00c7cf00f46500f4c9009b98000de900c9ed00ed3c00ffb8004e0e00403300e2c1004b4b009fab00ed2900950ff10011cb001a7300bc2a002106000d7000ba3f003214000d2500fd2c00226000d86b00c822005908006c40008b0000e22e00b2de00f026008b6c00038d0024d580725d00e61900bd2c00a063000acc00759700d682002a500030930072680000af0032d800262600337300daa500594800abc70088af00cc77009c2200b1bd00a37500887700380000486d00e9f000e2e000fdb6005d3a00726400fa8a009df5005e2600a25a008df300fb4000f538008803009d8200ad4c00f56e0077c2004e7900083a00f8fa00e156008b52007e6e00c1a0308e2d0040830028b600b7850088d4007d13002534003fa700896e0083e60079cf00af5600c76100223300679ff100277b00404f00107200a6650025ba0029ef00d31700413500ee4c008f0c003a140077fb0066c100966200f18a001661008fa300670e004bd000c69e005d52009b0f0089c100e0f600d2f300306e00925400f85804bb40086d480026a20036610012260074e40010bf0038b9408c5100e40600f9fb00899d006c3d00918800d7cf00b00d006c6700abb7008624000a2900faf1002e0b00b840405d2c00f1c80074e500e5e500ef7906f74200dcda00de0000028e000ea500515900ba00407fb100d396001f6700ddde00b095003cad00a2a400450400e71f009d920032cc00cffd00333300c398007c5f00433700ae11009b5400c78900e6e8009f32005010101003b"))
  (def d (Gif decode (first r) 0 (List ref 2 r)))
  (list (first d) (List ref 1 d) (Crc32 of (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d))))))
```
---
    (48 48 1908815284)

### the size, from the header alone

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "4749463839610d000700f00000ff00000000ff21f90400000000002c0400020005000300000204840f8157003b"))
  (Gif size (first r) 0 (List ref 2 r)))
```
---
    (13 7)

## malformed images

### not a GIF

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "00494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b"))
  (guard (e (e msg)) (Gif decode (first r) 0 (List ref 2 r))))
```
---
    "Gif: not a GIF: the signature does not match"

### the file ends early

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "4749463839610d000700f20000ff0000e9e92c0202fd5252adfffffcffffa000ff0000000021f90400000000002c000000000d00070000031d08aad4"))
  (guard (e (e msg)) (Gif decode (first r) 0 (List ref 2 r))))
```
---
    "Gif: the file ends early"

### an image with no colour table

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "4749463839610200010070010021f90400000000002c0000000002000100000202440a003b"))
  (guard (e (e msg)) (Gif decode (first r) 0 (List ref 2 r))))
```
---
    "Gif: an image with no colour table"

### the trailer before any image

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "47494638396102000100f00100000000ffffff3b"))
  (guard (e (e msg)) (Gif decode (first r) 0 (List ref 2 r))))
```
---
    "Gif: no image before the trailer"

### a block that is neither an extension nor an image

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-hex "47494638396102000100f00100000000ffffff00"))
  (guard (e (e msg)) (Gif decode (first r) 0 (List ref 2 r))))
```
---
    "Gif: a block that is neither an extension nor an image"

## written

A written file is checked two ways: its bytes against the format, worked
out by hand, and its pixels by decoding it again.  `spec-gif-back` encodes
W x H indexes, the Nth being `(index N)`, with a table of COUNT greys,
decodes the file, and answers whether every pixel is its index's grey.

### the header: the signature, the screen and a global table of two

The packed byte f0 is a global table, 8 bits a colour, 2 colours.

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (Bytes hex (Gif header 2 1 (list (list 0 0 0) (list 255 255 255)) ())))
```
---
    "47494638396102000100f00000000000ffffff"

### a table of three is filled to four with black, and a loop count is a NETSCAPE2.0 block

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (Bytes hex (Gif header 3 2 (list (list 255 0 0) (list 0 255 0) (list 0 0 255)) 0)))
```
---
    "47494638396103000200f10000ff000000ff000000ff00000021ff0b4e45545343415045322e300301000000"

### a header with no table

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (Bytes hex (Gif header 3 2 () ())))
```
---
    "47494638396103000200700000"

### a frame of two indexes: the codes clear, 0, 1 and end, at 3 bits

4, 0, 1 and 5 packed from the low bit are 0x0a44.  The graphic control
extension's 04 leaves the image in place.

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (Bytes hex (Gif frame (Bytes of-list (list 0 1)) 2 1 0 0 0 () ())))
```
---
    "21f90404000000002c0000000002000100000202440a00"

### a frame at an offset, with a delay, a transparent index and a table of its own

Half a second is 50 hundredths, 0x32.

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (Bytes hex (Gif frame (Bytes of-list (list 0 1)) 2 1 3 4 50 (list (list 0 0 0) (list 255 255 255)) 1)))
```
---
    "21f90405320001002c030004000200010080000000ffffff0202440a00"

### the indexes are a region: a start past the buffer's first byte

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def r (Bytes of-list (list 9 9 0 1)))
  (Bytes hex (Gif frame (list (first r) 2 2) 2 1 0 0 0 () ())))
```
---
    "21f90404000000002c0000000002000100000202440a00"

### a still image comes back: eight colours, 13 x 7

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def spec-gif-back
    (fn (_ w h count index)
      (def n (* w h))
      (def grey (fn (_ i) (/ (* i 255) (if (< count 2) 1 (- count 1)))))
      (def ix (List map index (List range 0 n)))
      (def g (Gif encode w h (List map (fn (_ i) (list (grey i) (grey i) (grey i))) (List range 0 count))
               (Bytes of-list ix)))
      (def d (Gif decode (first g) 0 (List ref 2 g)))
      (def want
        (Bytes of-list
          (List fold (fn (_ acc i) (pair (grey i) (pair (grey i) (pair (grey i) (pair 255 acc))))) ()
            (List reverse ix))))
      (list (first d) (List ref 1 d) (Bytes same? (list (List ref 2 d) 0 (* 4 n)) want))))
  (spec-gif-back 13 7 8 (fn (_ i) (% (* i 3) 8))))
```
---
    (13 7 #t)

### one colour, 64 x 64: a long run

```x
(spec-gif-back 64 64 1 (fn (_ i) 0))
```
---
    (64 64 #t)

### 256 colours of noise, 96 x 96: the codes reach 12 bits and the table is cleared

Each index is a step of a linear congruential sequence, so few strings
repeat and 9216 indexes make more than 4096 codes.  The sequence is
75 s + 74 modulo 65537, whose products stay within a 32-bit word.

```x
(do (def seed (pair 1 ()))
  (spec-gif-back 96 96 256
    (fn (_ i) (do (%set-first! seed (% (+ (* (first seed) 75) 74) 65537))
                  (% (first seed) 256)))))
```
---
    (96 96 #t)

### 160 x 128 of noise: written by the compiled loops, where the host compiles

The loops over an image's indexes are compiled once the images written
have 20,000 indexes between them, and this one has 20,480.  Where the
assembler lane compiles a form, the entry `gif` is compiled after it;
on any host the pixels come back.

```x
(do (import x/tool/compiled)
  (def seed (pair 1 ()))
  (def back
    (spec-gif-back 160 128 256
      (fn (_ i) (do (%set-first! seed (% (+ (* (first seed) 75) 74) 65537))
                    (% (first seed) 256)))))
  (def lane
    (guard (_ #f)
      ((fn (_) (import x/tool/compile compile-asm) (compile-asm (lit (fn (_ a) (+ a 1)))) #t))))
  (list back (if lane (eq? ((Compiled named (lit gif)) state) (lit compiled)) #t)))
```
---
    ((160 128 #t) #t)

### a frame at an offset with a transparent index, decoded

A 4 x 3 screen; the frame is two indexes at column 1 of row 1, the
first transparent.  Only the pixel at column 2 of row 1 is drawn.

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def g (Bytes join (Gif header 4 3 (list (list 0 0 0) (list 255 255 255)) ())
                     (Gif frame (Bytes of-list (list 0 1)) 2 1 1 1 0 () 0)
                     (Gif trailer)))
  (Bytes hex (list (List ref 2 (Gif decode (first g) 0 (List ref 2 g))) 0 48)))
```
---
    "000000000000000000000000000000000000000000000000ffffffff0000000000000000000000000000000000000000"

## not written

### a size, a delay and a loop count out of range

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (def two (Bytes of-list (list 0 1)))
  (list (guard (e (e msg)) (Gif header 0 1 () ()))
        (guard (e (e msg)) (Gif header 1 65536 () ()))
        (guard (e (e msg)) (Gif header 1 1 () 65536))
        (guard (e (e msg)) (Gif frame two 2 1 0 0 65536 () ()))
        (guard (e (e msg)) (Gif frame two 2 1 0 0 0 () 256))))
```
---
    ("Gif: a width of 1 to 65535" "Gif: a height of 1 to 65535" "Gif: a loop count of 0 to 65535" "Gif: a delay of 0 to 65535" "Gif: a transparent index of 0 to 255")

### a colour table of more than 256, and fewer indexes than pixels

```x
(do (import x/codec/gif) (import x/codec/bytes)
  (list (guard (e (e msg)) (Gif header 1 1 (List map (fn (_ i) (list i i i)) (List range 0 257)) ()))
        (guard (e (e msg)) (Gif frame (Bytes of-list (list 0 1)) 3 1 0 0 0 () ()))))
```
---
    ("Gif: a colour table of 1 to 256 colours" "Gif: fewer indexes than the image has pixels")
