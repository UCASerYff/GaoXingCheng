#!/bin/bash
set -euo pipefail
umask 077
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_mac
mode=${1:-release}
case "$#:$mode" in
    0:release|1:--verify-only|1:--check-signing) ;;
    *) fail '用法：bash mac/build.sh [--check-signing|--verify-only]' ;;
esac
if [[ "$mode" != --verify-only ]]; then check_identity; fi
if [[ "$mode" == --check-signing ]]; then
    printf '%s\n' "Apple Development 签名身份可用，Team ${team_id}。"
    exit 0
fi

read_version
xcrun xcodebuild -version
[[ -s "$project/app/index.html" && -s "$project/assets/AppIcon.icns" && -s "$project/assets/AppIcon.png" ]] ||
    fail '缺少共享界面或应用图标。'
work=$(mktemp -d "${TMPDIR:-/private/tmp}/gaoxingcheng-build.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
app="$work/Build.noindex/$app_name.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" "$work/cache"
sdk=$(xcrun --sdk macosx --show-sdk-path)
flags=(-swift-version 5 -O -parse-as-library -target arm64-apple-macos14.0 -sdk "$sdk" -module-cache-path "$work/cache")
train="$project/mac/Train"
widgets="$project/mac/Widgets"
model=("$project/mac/LibraryStore.swift" "$project/mac/RhythmFootprints.swift" "$train/TrainData.swift"
    "$train/TrainEngine.swift" "$train/TravelTrainSnapshot.swift")
train_sources=("$train/TravelTrainStore.swift" "$train/TrainPage.swift" "$train/TrainWorldScene.swift"
    "$train/TrainRouteMap.swift" "$train/TrainMapPaths.swift" "$train/TrainSceneKit.swift"
    "$train/TrainTheme.swift" "$train/TrainArtReader.swift")
ai_sources=("$project/mac/ItineraryAI.swift" "$project/mac/PublicSource.swift")
ai_frameworks=(-framework Security -framework CryptoKit -framework CFNetwork)
app_sources=("${model[@]}" "$project/mac/GaoXingCheng.swift" "${ai_sources[@]}" "${train_sources[@]}"
    "$widgets/WidgetSnapshot.swift" "$widgets/WidgetPublisher.swift")
app_frameworks=(-framework AppKit -framework WebKit -framework SwiftUI -framework SceneKit -framework WidgetKit
    -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers)
xcrun --sdk macosx swiftc "${flags[@]}" "${app_sources[@]}" "${ai_frameworks[@]}" \
    "${app_frameworks[@]}" -lsqlite3 -o "$app/Contents/MacOS/$executable"

ditto "$project/app" "$resources/app"
cp "$project/assets/AppIcon.icns" "$resources/"
cp "$project/assets/AppIcon.png" "$resources/app/icon.png"
/usr/bin/python3 "$train/generate_geography.py" "$resources"
cp "$train/Geography-LICENSE.txt" "$train/Resources/"*.png "$resources/"
info="$app/Contents/Info.plist"
cp "$project/mac/Info.plist" "$info"
plutil -insert CFBundleShortVersionString -string "$version" "$info"
plutil -insert CFBundleVersion -string "$build" "$info"
plutil -lint "$info" "$project/mac/App.entitlements"
check_bundle "$app"
check_version "$app"

xcrun --sdk macosx swiftc "${flags[@]}" "${model[@]}" "$project/mac/ModelTest.swift" -lsqlite3 -o "$work/ModelTest"
GAO_TEST_GEOGRAPHY="$resources/Geography.json" "$work/ModelTest" "$work/Fixture"
xcrun --sdk macosx swiftc "${flags[@]}" "$project/mac/LibraryStore.swift" "${ai_sources[@]}" \
    "$project/mac/ItineraryAITest.swift" "${ai_frameworks[@]}" -o "$work/ItineraryAITest"
"$work/ItineraryAITest" "$work/AIFixture"
if [[ "$mode" == --verify-only ]]; then
    xattr -cr "$app"
    bash "$widgets/build.sh" "$app" "$work" "$version" "$build" -
    check_receiver_resources "$app"
    smoke="$work/Smoke.noindex/$app_name.app"
    mkdir -p "$work/Smoke.noindex"
    ditto "$app" "$smoke"
    xcrun --sdk macosx swiftc "${flags[@]}" -D GAO_MAC_VERIFY "${app_sources[@]}" "$project/mac/NativeSmoke.swift" \
        "${ai_frameworks[@]}" "${app_frameworks[@]}" -lsqlite3 -o "$smoke/Contents/MacOS/$executable"
    /usr/bin/codesign --force --sign - "$smoke"
    "$smoke/Contents/MacOS/$executable" --data-dir "$work/NativeSmoke" --legacy-dir "$work/Fixture/legacy"
    /usr/bin/codesign --force --sign - "$app"
    /usr/bin/codesign --verify --deep --strict "$app"
    printf '%s\n' "macOS ARM64 程序、隔离足迹与列车迁移、足迹小组件及 AI 已核验，V${version}，构建 ${build}。"
    if [[ -n "${GAO_MAC_VALIDATION_ARTIFACT_DIR:-}" ]]; then
        mkdir -p -- "$GAO_MAC_VALIDATION_ARTIFACT_DIR"
        out=$(cd -- "$GAO_MAC_VALIDATION_ARTIFACT_DIR" && pwd -P)
        release=$(cd -- "$project" && pwd -P)/Release
        [[ "$out/" != "$release/"* ]] || fail '验证候选需要保存至 Release 以外的目录。'
        validation_name="$executable-macOS-arm64-VALIDATION-$version-build$build.zip"
        ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$validation_name"
        /usr/bin/unzip -tq "$work/$validation_name"
        (cd "$work" && shasum -a 256 "$validation_name" > "$validation_name.sha256")
        mv -f -- "$work/$validation_name" "$work/$validation_name.sha256" "$out/"
        printf '%s\n' "本地验证压缩包（ad-hoc）" "$out/$validation_name" "$out/$validation_name.sha256"
    fi
    exit 0
fi

xattr -cr "$app"
bash "$widgets/build.sh" "$app" "$work" "$version" "$build" "$signing_identity"
/usr/bin/codesign --force --sign "$signing_identity" --identifier "$bundle_id" --timestamp=none \
    --requirements "=designated => $requirement" --entitlements "$project/mac/App.entitlements" "$app"
check_signature "$app"
disk="$work/Disk.noindex"
mkdir "$disk"
ditto "$app" "$disk/$app_name.app"
ln -s /Applications "$disk/Applications"
check_signature "$disk/$app_name.app"
hdiutil create -quiet -volname "$app_name V$version" -srcfolder "$disk" -format UDZO "$work/$package_name"
hdiutil verify -quiet "$work/$package_name"
(cd "$work" && shasum -a 256 "$package_name" > "$package_name.sha256")
mkdir -p "$project/Release"
mv -f "$work/$package_name" "$work/$package_name.sha256" "$project/Release/"
printf '%s\n' "$project/Release/$package_name" "$project/Release/$package_name.sha256"
