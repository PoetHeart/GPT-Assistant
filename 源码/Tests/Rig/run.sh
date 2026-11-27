#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/dragon-playback.XXXXXX")
app="$run_dir/Playback.app"
./源码/build.sh "${1:---fleet}" "$app"
/usr/bin/plutil -replace CFBundleIdentifier -string local.dragon.qa.playback "$app/Contents/Info.plist"
sed '$d' 源码/main.swift > "$run_dir/main.swift"
cat >> "$run_dir/main.swift" <<'SWIFT'
let qa = MainActor.assumeIsolated { PlaybackCheck(delegate) }
Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in MainActor.assumeIsolated { qa.run() } }
app.run()
SWIFT
sources=()
for file in 源码/*.swift; do
    [[ "$file" == "源码/main.swift" ]] || sources+=("$file")
done
swiftc -swift-version 5 -O "${sources[@]}" 源码/Tests/Rig/PlaybackCheck.swift "$run_dir/main.swift" -o "$app/Contents/MacOS/DragonCompanion"
codesign --force --sign - "$app"
mkdir -p "$run_dir/sessions"
CODEX_HOME="$run_dir" "$app/Contents/MacOS/DragonCompanion" -loginItemInitialChoiceV2 YES -gravityOnRelease NO -focusPassThrough NO -dialogueBubbles NO
