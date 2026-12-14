#!/bin/bash
cd "$(dirname "$0")"
for c in "$@"; do
  npx remotion render $c out/$c.mp4 --codec=h264 --crf=20 --chrome-mode=chrome-for-testing "--browser-executable=/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --concurrency=4 > out/$c.log 2>&1
  echo "$c done" >> out/render.log
done
