#!/bin/bash
# Prints, as a JSON list, every English key the interface looks up in the app's Localizable strings, as the compiler sees them.
# A host compares it with its translations.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# keys <module> [swiftc options]
keys() {
    local module=$1; shift
    mkdir "$work/$module"
    xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx26.0" -module-name "$module" -c -wmo -o "$work/$module.o" \
        -emit-localized-strings -emit-localized-strings-path "$work/$module" "$@" $(find "Sources/$module" -name '*.swift')
}

keys BaruchUI
if [ -d Sources/BaruchKit ]; then
    # They import other targets, so those are built first. Packages' C headers are found through their module maps.
    swift build --target BaruchKit >&2
    built=$(swift build --show-bin-path)
    headers=()
    while read -r map; do headers+=(-I "$(dirname "$map")"); done < <(find .build/checkouts -name module.modulemap)
    # Swift Package Manager names the package after its folder. What is shared only inside the package needs the same name.
    package=$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g')
    # BaruchCore and BaruchNotes: what an engine or an AI says when it fails, shown as it is.
    for module in BaruchKit BaruchCore BaruchNotes; do keys "$module" -package-name "$package" -I "$built" "${headers[@]}"; done
fi
# The empty key belongs to buttons nobody sees.
jq -s '[.[].tables.Localizable[]?.key | select(. != "")] | unique' "$work"/*/*.stringsdata
