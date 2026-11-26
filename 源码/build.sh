#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-小龙娘.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -swift-version 5 -O 源码/*.swift -o "$app/Contents/MacOS/DragonCompanion"
cp -R 素材/动作 "$app/Contents/Resources/"
cp 素材/{Dragon.icns,LICENSE.txt} 感谢对方提供素材.txt "$app/Contents/Resources/"
cp 源码/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
