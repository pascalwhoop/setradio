#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Play Link Next
# @raycast.mode silent
# @raycast.packageName SetRadio
# @raycast.icon 🔗
# @raycast.argument1 { "type": "text", "placeholder": "YouTube link (empty = clipboard)", "optional": true }
url="${1:-$(pbpaste)}"
enc=$(/usr/bin/python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=""))' "$url")
open -g "setradio://next?url=$enc"
echo "Fetching, it plays next"
