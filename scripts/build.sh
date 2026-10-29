#!/bin/zsh
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIGNING_IDENTITY="${ZIVOICE_CODESIGN_IDENTITY:-Zilan Local Development Code Signing}"
mkdir -p "$ROOT/build/module-cache" "$ROOT/build/previous"
STAGE="$(mktemp -d "$ROOT/build/.bundle-XXXXXX")"
APP="$STAGE/ZiVoice.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
xcrun swiftc -swift-version 5 -O -module-name ZiVoice -module-cache-path "$ROOT/build/module-cache" -target arm64-apple-macosx14.0 "$ROOT"/native/*.swift -o "$APP/Contents/MacOS/ZiVoice" -framework AppKit -framework WebKit -framework AVFoundation -framework Speech -framework CoreAudio -framework Security -framework ServiceManagement
xcrun clang++ -std=c++17 -O3 -target arm64-apple-macosx14.0 -I/opt/homebrew/opt/whisper-cpp/include -I/opt/homebrew/opt/ggml/include "$ROOT/native/WhisperWorker.cpp" -L/opt/homebrew/opt/whisper-cpp/lib -L/opt/homebrew/opt/ggml/lib -lwhisper -lggml -o "$APP/Contents/MacOS/zivoice-asr-worker"
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$APP/Contents/MacOS/zivoice-asr-worker"
cp "$ROOT/native/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/native/qwen_asr_worker.py" "$APP/Contents/Resources/qwen_asr_worker.py"
for asset in index.html app.js app.css product.css; do cp "$ROOT/web/$asset" "$APP/Contents/Resources/web/$asset"; done
codesign --force --sign "$SIGNING_IDENTITY" --identifier com.zivoice.desktop --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
if [ -d "$ROOT/build/ZiVoice.app" ]; then mv "$ROOT/build/ZiVoice.app" "$ROOT/build/previous/ZiVoice-$(date +%Y%m%d-%H%M%S).app"; fi
mv "$APP" "$ROOT/build/ZiVoice.app"
rmdir "$STAGE"
printf '%s\n' "$ROOT/build/ZiVoice.app"
