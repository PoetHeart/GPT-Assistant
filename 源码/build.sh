#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
    --fleet) edition=舰装版; shift ;;
    --q) edition=Q版; shift ;;
    --original) edition=原版; shift ;;
    "") edition=all ;;
    -*) echo "Usage: $0 [--fleet|--q|--original] [output.app]" >&2; exit 2 ;;
    *) edition=舰装版 ;; # Existing callers pass only the output path.
esac
[[ $# -le 1 ]] || exit 2
work=$(mktemp -d)
trap 'rm -f "$work/DragonCompanion"; rmdir "$work"' EXIT
swiftc -swift-version 5 -O 源码/*.swift -o "$work/DragonCompanion"
package() {
    local label="$1" app="$2" art=素材/机装动作 icon=素材/Dragon.icns id=local.dragon.companion
    if [[ "$label" == Q版 ]]; then
        art=素材/动作
        icon=素材/Q版/Dragon.icns
        id=local.dragon.companion.q
    elif [[ "$label" == 原版 ]]; then
        art=素材/原版/动作
        icon=素材/原版/Dragon.icns
        id=local.dragon.companion.original
    fi
    local contents="$app/Contents"
    mkdir -p "$contents/MacOS" "$contents/Resources/动作"
    cp "$work/DragonCompanion" "$contents/MacOS/DragonCompanion"
    /usr/bin/rsync -a --delete "$art/" "$contents/Resources/动作/"
    cp "$icon" "$contents/Resources/Dragon.icns"
    cp 素材/LICENSE.txt "$contents/Resources/"
    if [[ "$label" == Q版 ]]; then
        cp 素材/Q版/感谢对方提供素材.txt "$contents/Resources/"
    else
        rm -f "$contents/Resources/感谢对方提供素材.txt"
    fi
    cp 源码/Info.plist "$contents/Info.plist"
    /usr/bin/plutil -replace CFBundleIdentifier -string "$id" "$contents/Info.plist"
    /usr/bin/plutil -replace DragonEdition -string "$label" "$contents/Info.plist"
    /usr/bin/plutil -replace CFBundleName -string "小龙娘-$label" "$contents/Info.plist"
    codesign --force --sign - "$app"
}
if [[ "$edition" == all ]]; then
    package 舰装版 小龙娘-舰装版.app
    package Q版 小龙娘-Q版.app
    package 原版 小龙娘-原版.app
else
    package "$edition" "${1:-小龙娘-$edition.app}"
fi
