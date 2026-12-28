# Zstd: Zstandard frames in pure x-lang
# @lib ../tests/x/lib/zstd.x
# @weight 3

Each case decompresses frames the zstd tool (v1.6.0) wrote, carried here
in hex, and answers the output's length and CRC32 and the input bytes
used; the length and CRC32 are those of what `zstd -d` gives back for the
same bytes.  The inputs were chosen, by reading each frame's block and
section headers, so that between them the cases take every block type,
literals type and sequence table mode.  Some frames are made by hand or
are the tool's with bytes changed: a content size in 8 bytes, which the
tool writes only from 4GB; a block's raw literals, all one byte, written
as a one-byte literals section; a dictionary id of 0; a skippable frame;
and each refused frame.  `%zs-sum` decodes a frame and `%zs-refused`
answers the label and message a refused one raises.

The harness loads the decoder, so `make test-x` runs these cases on the
decoder as a state image carries it, and `IMG=0` on one loaded from
source.  The predefined FSE tables are among what must come through the
image whole: the compressed blocks' sequences decode with them.

## frames

### a raw block, the content size in one byte; then a streamed frame, a window and no size

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (list (%zs-sum "28b52ffd200529000068656c6c6f") (%zs-sum "28b52ffd005829000068656c6c6f"))))
```
---
    ((5 907060870 14) (5 907060870 14))

### content sizes in 2, 4 and 8 bytes

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (list (%zs-sum "28b52ffd04684d000010616201008ba90e0ba287b6cc") (%zs-sum "28b52ffd04684d0000087a01006c11391002c05d7092") (%zs-sum "28b52ffde0050000000000000029000068656c6c6f"))))
```
---
    ((400 17839306 22) (70000 1436241107 22) (5 907060870 21))

### a dictionary id of 0, which names no dictionary

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd21000529000068656c6c6f")))
```
---
    (5 907060870 15)

### a content checksum, verified

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd04582103004420823cfde6f1c26b30f90ec7dd01e4887534a20f0b0d04c36ed80e71e0fd77b07670eb940bd5335f973daad8619b91ffc911f57cced458bbbf2ce03753c9bdfa0ff0169dc9575674066676cfb0b4eb8902c44269da1cf6ba66d3f8b6d4b100a9ea0e7581a93c79")))
```
---
    (100 1311296407 113)

### a block of one byte repeated, after a compressed one

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd040044000008610100fc2b2004e30e006158c16f4c")))
```
---
    (1500 1432638763 25)

### frames back to back, a skippable frame between

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd200529000068656c6c6f502a4d180300000078797a28b52ffd206445000010616101003f012c")))
```
---
    (105 3006543538 42)

## literals

### raw literals

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd206445000010616101003f012c")))
```
---
    (100 2943384164 17)

### one byte repeated

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd040000200084945f764b735f42246d960fdc40078d4b2b86e6df4783b677f9dbbadca03cb186e545e1e35a96675bb681beeb868fca42fb787863bb4325dcedc701d9167348fee38151d380b367bf4679fe6c1513b7ae5d97625439735523db13e1af2f01409f3ed09a8927f0bb1202a3ab4ffef2726a9710c0504a84d96e84d978b67d93db68b3d913a2cbeb2c2317029c61e6f6c7aa1f94de464b1a39bc506f9d9bc69411b14133b8fbe2de16b3974219a55540027f4c2df5be24b0876d18797ae163c91b1a3b46bdcb994c98852cbe1a0f5507368a2eaad952941438309dcfc6f1c7894d4ce69a010e848da9737ebfd550f7d1854feced63c0f3610e11f65b403402449d29fe1c6ddb0d0b49984e1bdb8373f90b307ca104e6ae701ada780633bc4beeb444b074912f8344405b351c480decb6c3ffd322e38fadc23f69a7c027f4d4990de5c7d2f61f28806e014aa6996adc9605682d394122c56ca05108515e191c76df5bd129f94f391bb21a592eda9cd7987d8690d5908f6c312b52183d824c709c3334fce23517d746f477f4a9ba3f01fa2d3389e507d74700477cb24ddbdf09b6b9a8b262364b5156da1ddd3ffbd26a4ec00acbc9aedbcc93297ccd5619ece134e74916600d7bde16ff8bd915b361eacc51e169dcc91dc8ce7161d868131208e4c9cd43e82cfcfae529061efa5a7a3a0ed768eef512d415678dff4c4b4f085a229656f363fc007f22ef3b2121c65b621c0ec369e6a849e559477b27db56ccd37d9e92e70336e2ea785e870aed6f8d0041d8a97be109cc8a334612a8e20e242638ba2b5af8ef00ee09adb028d0d12a6bae4f3c4f26c695fd92d565fe6334c49a17279ce765f10418da24f29c6b3ea5059af10a54a81395dc00d844d819bd4e55bac47f99f5690b31a0561c7e7090b6cc9205076184217b4635d5c9e296a18221d89174de3ef67d3522693baa6f562eb1cc7e61a33f28a7d2efd7c6cc26bbd35b8597c0f5224a21b406aab6d5d4c650376dcb35693fcad1fa69ce248ae5e003bb6191fe8c5cbf93ac865d16a12c4b768496bb0ff42d5ac2edd8b3d4320a855a7a23040836d4795868e85fa936dd283dd8cc1be496209f826839f525ef1296e256bbfe6584efd4a289c04ea5102afa6ad995b0da68c619f5d005a98e9c27d9291b9c7b6b25e10a41ecf96b0106375d1340979813e4e33297c7771206f88cf45e495e350fae0d158a538ea3c4b6746b9073a7a627c35a144367eff082172b1d2488f232f1b080f20d41a7945994c481b2d6edcf566f2056ef7bda4c4a17a648ad34e6adba006a04d698c74e80121ad373a650381d3af35940d350db856d0217d270ef7be28e9668fb1ed38b39b6a4e6e778a241a9748663a0c45aafaeef13edc8bfc83dfa163d30ff3177162ee92ceada8d3e0f6eaeff149dab3e8a5b40cd6d415a5b818500002951054001623b2bed9cb6c46ef391843097f19e")))
```
---
    (1118 2388264065 1056)

### Huffman, one stream: the weights written directly, and FSE-coded

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (list (%zs-sum "28b52ffd0448250200820c108701120200875ce5094efd8611176cc8e3d8ccd664eb931b5f86ef6daa24803e10bf886c80d30bbb6d9cf1191f8a71b7203b1e2481da6dc240ec0f0acb8b630100e1d5fe9c") (%zs-sum "28b52ffd0400050300820c1708c0778c6c87ad8a67da3f1baf0b0f54a2e1d69462a3786a4efce8082832baf8e10ee29b3adac9bcf5f4b9cb5c5464629ca974f6a0b926c6ce77ddb1305ed1c70697b8205b2004dab0a5b89c2de803f662eefa4e43db371cf421900d00847128a7"))))
```
---
    ((200 117467258 81) (200 2195513973 109))

### Huffman, four streams

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd04002d0500465f2887022102002700250025000182320e5606386322e0494244320216082ec1c970d264694876ad891fe89c1e273a0e4882f601c52ef6d9026015c88818193718e84bbd24c44540f611166942f0fa625fa446452a678487a4225ac6ba8166fbbc2f903e09742a3d498ca51ca30df0e74f404e0e002e2733b9291ce87a43018a9bd5181822a48205797a60d64a08480849a60ec7f30d8b103f3232700ed3a47bb2ff7400887f9552")))
```
---
    (500 865165748 178)

### treeless: the blocks after the first reuse its Huffman table

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-sum "28b52ffd0408c408005a7d1c0404e00f81513f003f003f0037b1df191c1f455c10be003c731415a37748fd1ff8396e2e194ea75bdebadf0b19d4c54e97823a20c1fca88bcf00e338ea1f5ab032e8e997deb5f4872e0667458a3b442ef521bfab342bd4ead87edcf74ee1c7c0dafeb4ffbe7a22433b5473770714699b9256987d57ad86edcb07558b73f29545e0c5fd1a6c4100298f655a3dc4baf3d04373a6fb259d2197ef49e533898c4dfb6ae850dc6d07bd45127fc6240d51ac31580a3cafa4b3e5d6a6c529a352ada58f55a3cfcb5753fe4159f25684f83ab6d53b08c30f9e6a31811d86740c47f84d3c4290affe4fab6e3fda36a05dd5c0b421937ba6218966d0e6136076c9f2eb856c8865801f455ac70b0300ab5217975204407c6a034d3d040097b91e1d001d001d00c8ba1d623382d9e8a0b5c20e05ca5c1e475da7162d1de684a0c391f5ba4ff52964f2fc673ed4d5fbdc1723bc1fd994d2985fe78608d6feaefed8f41247181f55067f0fed00b4f5f4a540ac184e89b52d2df0aba9cae180a9ab95d11ad1b824b72a78f96fb3bf7225274ba6e0d5609e8177d82619020060bb16975293b9073ba61a54")))
```
---
    (3000 2245465170 431)

## sequences

### one code repeated, for each of literal length, match length and offset

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (list (%zs-sum "28b52ffd04086403006071713031323334353637383926a8e0f7373042478acc3c11bc44f083846f0446688410e9f86f5d94388f180d9c946136ea4ae0959556c3e06bfb239327121390a87617f48c4b75c1726333b55370b850a867e2c1f521a79db2420e57470be452b39abecd7b8aa9b1af920205020000164000c559a04458a0d8b748d989167c52510ea8cfb439bd3f9176bc4e145c4ea145488de5938a2c950e48967e4f96f09574ccb304af88f4d55ba2d2d848226d2cd5ea") (%zs-sum "28b52ffd0458550200428b0e8701210200fe0e9412f26e06705829ff30e3643876e4027e1e901215495aac4524b27a7f8e49c34d32591c9aa0b1ea8a6f34405c6a4b10ce6c32040402c631a018ac9e9a6989027abc92cd") (%zs-sum "28b52ffd0400fd010012840c19c0a7355b43ddb9df3deb15f79ef32e364c4a2b2f7b109e80031b55f32771e7a333e02a9e7079a6723c4582d0e47628bd0f051000c328cdac806d757677305c"))))
```
---
    ((3595 691543348 188) (200 1329825993 87) (100 2089873903 76))

### FSE tables the block describes

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (list (%zs-sum "28b52ffd04003d010068713031323334353637383971710980d0fb3d632cac2da2a34d98f0bc2cba5a5cc64b3c833453a3a2c6a4") (%zs-sum "28b52ffd04609d0100b871713031323334353637383971303132333435363738390aa0d0fb3d40828a1f38ae814a1ea2927484e5e1f6096e5ce0c03206db395d") (%zs-sum "28b52ffd0408050300e06162626162616262626161626162626162616261626161626261616222a840cd7450824296371010238d9dc562b288b86ce0af4d7985398187acc609e7e62b1be9d2d42069508c0d09b05de69a7019026669bc56134e28847d5e4e271a97026ef40cec"))))
```
---
    ((368 1472853612 52) (371 3537519662 64) (300 3656760182 109))

### repeated tables: the block before's, for each code

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (list (%zs-sum "28b52ffd04007402008871717130313233343536373839713031321aa0f0d9df4042e49c1e2b72f6e73132f4c1963d2462d12a24895c9f0478eefca87b06cec4bd68e303e649864a1ce54faa2b8f7bc8e329104e5f9e295d010010717110c02e1b604e71984765f1d803020d60a302192a2b9bb444040824ccc55e508b9a6270be904e53d124ae2c17") (%zs-sum "28b52ffd04087c0300687171713031323334353637383929a8e0f73b1020814293d60d11bc0311fe8e111e154e4ebb0e40679fd077529e5415a55268795835bd0e3e389f532733c465fc734467564253430372d58fdc592de258c88e8328cd1fbe09b702d6d1a1973c064866bc6743a3f3ef62d6f210e0149c02000021480011fc3f43f077849b0273f57c775670129cbff0f3753c769650b9ddfe0cee205790dc1819f28467f2c2257030033566a71e1468ce980bc0380b37eb699bcbf3985280daae8919d490b202c5930c80036c02000839228ce00f693807cc16a91fdc782e6d61a2d45fac75dbd0bad17b55bb19ba090232fdc4c85087369bc3f3beff3c4151787649aeed38e8f54b486d54c12e6dd577941f96847a199463a69c02950100001040000ccad0ad91d31f14ddf1a13549a2f3b1c42eb3046be449d86409f28534218a74aca5f4e793ee759666071dd8a4011137a107") (%zs-sum "28b52ffd0408fc0300987171713031323334353637383930313233343534a0e0f73b50a2418af9b86715114ec79204b2c91d5960aabdf4b0f4f89c74c248e5948307aba748429518299dc049d41d11f7b43cccec5d300594ef58aaa1380440925b131d24a280f8ed39f34a4ebd4987a4e0dcfb8834b5496a8e04cf5772e678bea524c90964dae42934030000367800117c02127eca18e119818542a596076c0c0bfd97b46e18f5167916bd1a0c2041e20a918835a0e10e45467d8af89f7268ba3cca3ac0d3114bd45386f0ce61100c92748877c0f79cf5624aa52207e8bb8c5150f2a53691375252baca883877e936a0295c030010717136b0e00f398a40a116f2861c5d24585a2fd7089710221fda948b37c28174d7731dcf554bc147418f8d8240b8209d8749088fe88d44168d2019f450904150a2ae2d19c8d9074726ea21618f2c64be16a33648831c89c7edc70e69cf91dc5fc84f2d78de133542030495010000187000a409f155a098d6ce63120c62105ab89ce2a214571380a7f3a0a2c43c2a312917575269928a6c1e9dd6b9e0ec442f441cb46f"))))
```
---
    ((1818 3812034633 137) (7227 2245870114 343) (7211 2733515711 408))

## refused

### not Zstandard: its magic number is wrong

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffe200529000068656c6c6f")))
```
---
    ('value "Zstd: not a Zstandard frame: its magic number is wrong")

### a frame header with its reserved bit set

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd280529000068656c6c6f")))
```
---
    ('value "Zstd: a frame header with its reserved bit set")

### a frame that needs a dictionary

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd21070529000068656c6c6f")))
```
---
    ('value "Zstd: a frame that needs a dictionary, which this decoder does not take")

### a block of the reserved type

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd20052f000068656c6c6f")))
```
---
    ('value "Zstd: a block of the reserved type")

### the input ends inside a block

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd206445000010616101003f")))
```
---
    ('value "Zstd: the input ends inside a frame")

### the input ends inside a skippable frame

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "502a4d18ff00000000")))
```
---
    ('value "Zstd: the input ends inside a skippable frame")

### a content size the content does not have

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd200629000068656c6c6f")))
```
---
    ('value "Zstd: a frame's content is not the size its header declares")

### a content checksum that does not match

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd04582103004420823cfde6f1c26b30f90fc7dd01e4887534a20f0b0d04c36ed80e71e0fd77b07670eb940bd5335f973daad8619b91ffc911f57cced458bbbf2ce03753c9bdfa0ff0169dc9575674066676cfb0b4eb8902c44269da1cf6ba66d3f8b6d4b100a9ea0e7581a93c79")))
```
---
    ('value "Zstd: the frame's content checksum does not match")

### treeless literals with no table before them

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd0448250200830c108701120200875ce5094efd8611176cc8e3d8ccd664eb931b5f86ef6daa24803e10bf886c80d30bbb6d9cf1191f8a71b7203b1e2481da6dc240ec0f0acb8b630100e1d5fe9c")))
```
---
    ('value "Zstd: treeless literals with no Huffman table before them")

### a repeated sequence table with none before it

```x
(do (import x/codec/zstd) (import x/codec/bytes) (import x/codec/crc32)
  (def %zs-sum (fn (_ hex) (let ((b (Bytes of-hex hex))) (let ((r (Zstd decode (first b) (first (rest b)) (Bytes length b))))
    (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))) (first (rest (rest r))))))))
  (def %zs-refused (fn (_ hex) (let ((b (Bytes of-hex hex)))
    (guard (e (list (Err label e) (e msg))) (do (Zstd decode (first b) (first (rest b)) (Bytes length b)) (lit decoded))))))
(write
  (%zs-refused "28b52ffd206445000010616101c03f012c")))
```
---
    ('value "Zstd: a repeated sequence table with none before it")
