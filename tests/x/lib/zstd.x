; Test harness: x-core.x and the Zstd decoder with what its specs use, so
; that from a state image the decoder is the image's, not one loaded fresh.
(include "lib/x-core.x")
(import x/codec/zstd)
(import x/codec/bytes)
(import x/codec/crc32)
