#!/bin/zsh
# Run only after the user has approved this exact model download.
set -eu
umask 077
MODEL_DIR="${ZIVOICE_MODEL_DIR:-/Users/muyz/Library/Application Support/ZiVoice/Models}"
DEST="$MODEL_DIR/ggml-base.bin"
EXPECTED="60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin"
mkdir -p "$MODEL_DIR"
if [ -e "$DEST" ]; then
  ACTUAL="$(shasum -a 256 "$DEST" | awk '{print $1}')"
  [ "$ACTUAL" = "$EXPECTED" ] || { print -u2 'Existing model differs; preserved without overwrite.'; exit 1; }
  print "$DEST"
  exit 0
fi
curl --fail --location --retry 2 --continue-at - --output "$DEST.part" "$URL"
ACTUAL="$(shasum -a 256 "$DEST.part" | awk '{print $1}')"
[ "$ACTUAL" = "$EXPECTED" ] || { print -u2 'Checksum mismatch; partial file preserved for investigation.'; exit 1; }
mv "$DEST.part" "$DEST"
print "$DEST"
