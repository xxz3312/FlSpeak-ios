#!/usr/bin/env bash
# Fetch only the pinned inference graph and license, not MLX / ONNX Runtime.
set -euo pipefail
dest="${1:?pass destination directory}"
mkdir -p "$dest"
cd "$dest"
base=https://huggingface.co/iky1e/DeepFilterNet3-Streaming-CoreML/resolve/dfc12319b3a62d09e9d51aace480c981067b9d7b
download() {
  local expected="$1" file="$2" actual
  mkdir -p "$(dirname "$file")"
  if [[ -f "$file" ]] && [[ "$(shasum -a 256 "$file" | cut -d' ' -f1)" == "$expected" ]]; then
    return
  fi
  curl --fail --location --retry 3 --connect-timeout 20 --max-time 180 "$base/$file" -o "$file.tmp"
  actual="$(shasum -a 256 "$file.tmp" | cut -d' ' -f1)"
  if [[ "$actual" != "$expected" ]]; then
    rm -f "$file.tmp"
    echo "Invalid model checksum: $file" >&2
    exit 1
  fi
  mv "$file.tmp" "$file"
}
download 6796e71c000712f22c30a9b8359b139ad363ea425fcae302ab85b85d728a2742 DeepFilterNet3-Streaming.mlpackage/Data/com.apple.CoreML/model.mlmodel
download 1114ff972e25679e7f9707da85eee62659e1bdf50199035ecacba12e4ec0425d DeepFilterNet3-Streaming.mlpackage/Data/com.apple.CoreML/weights/weight.bin
download 1a9e9a167e295175f2ff7704e11e7fdf573afdebee1b5a3ee0e5d72cc0ed89f0 DeepFilterNet3-Streaming.mlpackage/Manifest.json
download 1eaee808c5fb6b4e895ba30425285a5cdc5dd25bba2cd230f264c2200c331aec LICENSE-APACHE
download 24e6bb09c928af8d8e56268082f87413247ce36b39dd5d33add2f9893968065e LICENSE-MIT
