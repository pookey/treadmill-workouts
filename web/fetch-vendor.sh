#!/bin/sh
# Downloads what the body scan page runs on into web/site/vendor, so the page serves everything itself and talks to nobody.
# Exact versions, checked against their checksums. Used when the site is published, and to try it locally.
set -eu
cd "$(dirname "$0")"
cd site
mkdir -p vendor
get() { # name, sha256, address
  if ! echo "$2  vendor/$1" | sha256sum -c - >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "vendor/$1" "$3"
    echo "$2  vendor/$1" | sha256sum -c -
  fi
}
HF=https://huggingface.co
# ONNX Runtime Web, MIT
if [ ! -f vendor/ort-wasm-simd-threaded.wasm ]; then
  t=$(mktemp -d)
  curl -fsSL --retry 3 -o "$t/ort.tgz" https://registry.npmjs.org/onnxruntime-web/-/onnxruntime-web-1.31.1.tgz
  tar -xzf "$t/ort.tgz" -C "$t"
  for f in ort.wasm.min.mjs ort-wasm-simd-threaded.mjs ort-wasm-simd-threaded.wasm; do cp "$t/package/dist/$f" vendor/; done
  rm -r "$t"
fi
sha256sum -c - <<SUMS
c21d9c326d453a4a61398270c804d5979e118540597cb0c07f7b3d64e6098234  vendor/ort.wasm.min.mjs
30ed0b5cd1182ede931fea448afb567d4dc705ec957af09f108a2be5f770dac3  vendor/ort-wasm-simd-threaded.mjs
4b884c203b0fa48d057be3332c65513ff85aa3c5bddd6946acc0fab7ecda001d  vendor/ort-wasm-simd-threaded.wasm
SUMS
# MoveNet Lightning (Google), Apache 2.0: joints
get movenet.onnx 1ad4f8d6c2f776a9967db3993c9ca740bc350104f9d37c151dc183fc29a464ad \
  $HF/Xenova/movenet-singlepose-lightning/resolve/ed0f314bb7356fd1dbf1e4f52c2d40791bf6534f/onnx/model.onnx
# MODNet (Ke et al.), Apache 2.0: outline
get modnet.onnx 07c308cf0fc7e6e8b2065a12ed7fc07e1de8febb7dc7839d7b7f15dd66584df9 \
  $HF/onnx-community/modnet-webnn/resolve/6af52070d14deafc5e55ce6cc4d752a322cdff76/onnx/model.onnx
