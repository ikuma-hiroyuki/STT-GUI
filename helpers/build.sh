#!/bin/sh
# Swift製の補助ツール(OCR・Apple Speech)を bin/ にビルドする。
set -e
cd "$(dirname "$0")/.."
mkdir -p bin
swiftc -O helpers/ocr.swift -o bin/ocr
swiftc -O -parse-as-library helpers/apple_speech.swift -o bin/apple_speech
echo "built: bin/ocr bin/apple_speech"
