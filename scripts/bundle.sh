#!/bin/sh
# build/STT-GUI.app を組み立てて、アドホック署名する。
set -e
cd "$(dirname "$0")/.."
./helpers/build.sh
swift build -c release --disable-sandbox
BIN="$(swift build -c release --disable-sandbox --show-bin-path)"
APP=build/STT-GUI.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers"
cp "$BIN/STTGUI" "$APP/Contents/MacOS/STTGUI"
cp bin/ocr bin/apple_speech "$APP/Contents/Helpers/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.stt-gui</string>
    <key>CFBundleName</key><string>STT-GUI</string>
    <key>CFBundleExecutable</key><string>STTGUI</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSpeechRecognitionUsageDescription</key><string>音声ファイルを手元のMacで文字起こしします。</string>
</dict>
</plist>
PLIST
codesign --force -s - "$APP/Contents/Helpers/ocr" "$APP/Contents/Helpers/apple_speech"
codesign --force -s - "$APP"
echo "built: $APP"
