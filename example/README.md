# Examples

| File | What it shows | Platforms |
|------|---------------|-----------|
| [`example.dart`](example.dart) | Encode and decode entirely in memory | all, including web |
| [`decode_to_ppm.dart`](decode_to_ppm.dart) | Decode a `.jpg` file to a binary PPM, like `djpeg -ppm` | native |
| [`lossless_rotate.dart`](lossless_rotate.dart) | Rotate a JPEG without re-encoding, like `jpegtran -rotate` | native |

```sh
dart run example/example.dart
dart run example/decode_to_ppm.dart photo.jpg photo.ppm
dart run example/lossless_rotate.dart photo.jpg rotated.jpg 90
```

## In memory vs. on disk

`example.dart` is the one to read first. It uses no `dart:io`, so the same
code runs on the Dart VM and in a browser — useful if you are decoding bytes
that arrived from a network request, an asset bundle, or a file picker rather
than from a path.

The other two take file paths, so they are native-only. The JPEG work in them
is identical; only the input and output plumbing differs.

## A note on lossless transforms

`lossless_rotate.dart` never decompresses the image to pixels. It reads the
DCT coefficients, rearranges them, and writes them back out, so repeated
rotations do not accumulate generational loss the way decode-then-re-encode
would. Its output is byte-identical to `jpegtran -rotate 90 -trim -copy all`.

The `trim` flag matters: when the image dimensions are not a multiple of the
iMCU size, the edge blocks cannot be rotated reversibly. Setting `trim`
discards them, which is what makes the operation truly lossless.

## Running on the web

The library requires 64-bit integers, so on the web it needs WebAssembly:

```sh
flutter build web --wasm
```

`example.dart` runs unmodified under `dart2wasm` and produces byte-identical
output to native. It will *not* run on a JavaScript build — see the
[Platform support](../README.md#platform-support) section of the main README
for why, and for how to degrade gracefully on browsers that lack WebAssembly
garbage collection.
