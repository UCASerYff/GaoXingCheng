#!/bin/bash
set -euo pipefail

[[ $# == 5 ]] || { printf '%s\n' "用法：build.sh APP WORK VERSION BUILD IDENTITY" >&2; exit 2; }
widgets=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
project=$(cd -- "$widgets/../.." && pwd -P)
app=$1 work=$2 version=$3 build=$4 identity=$5
name=GaoXingChengFootprintsWidgets
bundle=com.gaoseries.GaoXingCheng.footprints.widgets
team=5G96498KGJ
plugins="$app/Contents/PlugIns"
appex="$plugins/$name.appex"
resources="$app/Contents/Resources"
mkdir -p -- "$plugins" "$work/widget-cache"

# Reuse the itinerary's offline place catalog without bundling a second full dataset.
/usr/bin/python3 - "$project/windows/assets/cities.json.gz" "$resources/FootprintWidgetPlaces.json" <<'PY'
import gzip
import json
import sys

with gzip.open(sys.argv[1], "rt", encoding="utf-8") as source:
    data = json.load(source)
catalog = {
    "continents": {row["id"]: row["continent"] for row in data["countries"] if row.get("continent")},
    "cities": {
        row["id"]: [row["countryID"]] + ([row["provinceID"]] if row.get("provinceID") else [])
        for row in data["cities"]
    },
}
with open(sys.argv[2], "w", encoding="utf-8") as destination:
    json.dump(catalog, destination, ensure_ascii=False, separators=(",", ":"))
PY

xcrun xcodebuild -quiet -project "$widgets/$name.xcodeproj" -target "$name" -configuration Release \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
    SYMROOT="$work/widget-products" OBJROOT="$work/widget-objects" \
    CLANG_MODULE_CACHE_PATH="$work/widget-cache" build
ditto "$work/widget-products/Release/$name.appex" "$appex"
info="$appex/Contents/Info.plist"
plutil -lint "$info" "$widgets/Widget.entitlements"
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$info"; }
[[ "$(read_plist CFBundleIdentifier)" == "$bundle" &&
    "$(read_plist CFBundleExecutable)" == "$name" &&
    "$(read_plist CFBundleShortVersionString)" == "$version" &&
    "$(read_plist CFBundleVersion)" == "$build" &&
    "$(read_plist NSExtension:NSExtensionPointIdentifier)" == com.apple.widgetkit-extension &&
    "$(xcrun lipo -archs "$appex/Contents/MacOS/$name")" == arm64 ]]

xattr -cr "$appex"
if [[ "$identity" == - ]]; then
    /usr/bin/codesign --force --sign - "$appex"
    /usr/bin/codesign --verify --strict "$appex"
    xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macos14.0 \
        -module-cache-path "$work/widget-cache" "$widgets/WidgetSnapshot.swift" "$widgets/WidgetPublisher.swift" \
        "$widgets/WidgetSmoke.swift" -framework WidgetKit -framework CryptoKit -framework ImageIO \
        -o "$work/WidgetSmoke"
    "$work/WidgetSmoke" "$resources" "$work/widget-fixture"
else
    requirement="identifier \"$bundle\" and anchor apple generic and certificate leaf[subject.OU] = \"$team\""
    /usr/bin/codesign --force --sign "$identity" --identifier "$bundle" --timestamp=none \
        --requirements "=designated => $requirement" --entitlements "$widgets/Widget.entitlements" "$appex"
    /usr/bin/codesign --verify --strict --test-requirement "=$requirement" "$appex"
fi
