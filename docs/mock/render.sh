#!/bin/sh
# docs/mock の HTML を docs/images の PNG にする(Google Chrome を使う)
set -e
cd "$(dirname "$0")"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for html in *.html; do
  name="${html%.html}"
  case "$name" in
    result-*) size=976,576 ;;
    overview|step2-transcribe|step4-post) size=1506,896 ;;
    *) size=1176,896 ;;
  esac
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
    --window-size=$size --virtual-time-budget=2000 --screenshot="$PWD/../images/$name.png" "file://$PWD/$html" >/dev/null 2>&1
  echo "images/$name.png"
done
