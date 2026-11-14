#!/bin/bash
# Übernimmt die aktuellen Finder-Favoriten in Spozfinder.
# (macOS erlaubt einer normal gestarteten App nicht, die Finder-Favoriten zu lesen –
#  aus dem Terminal heraus geht es.)
APP="${1:-$(cd "$(dirname "$0")/.." && pwd)/build/Spozfinder.app}"
[ -d /Applications/Spozfinder.app ] && [ -z "$1" ] && APP=/Applications/Spozfinder.app
"$APP/Contents/MacOS/Spozfinder" --sync-favorites 2>/dev/null
echo "Spozfinder neu starten (⌘Q und wieder öffnen), damit die Liste erscheint."
