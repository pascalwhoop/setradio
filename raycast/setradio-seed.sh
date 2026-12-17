#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Steer With Link (video or playlist)
# @raycast.mode silent
# @raycast.packageName SetRadio
# @raycast.icon 🧭
# @raycast.argument1 { "type": "text", "placeholder": "YouTube link (empty = clipboard)", "optional": true }
url="${1:-$(pbpaste)}"
enc=$(/usr/bin/python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=""))' "$url")
open -g "setradio://seed?url=$enc"
echo "Added as seed"
