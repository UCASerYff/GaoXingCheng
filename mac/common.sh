#!/bin/bash

project=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
app_name='搞行程'
executable='GaoXingCheng'
bundle_id='com.gaoseries.GaoXingCheng'
team_id='5G96498KGJ'
source_group='5G96498KGJ.com.gaojiezou.rhythm'
widget_group='5G96498KGJ.com.gaoseries.GaoXingCheng'
widget_bundle='com.gaoseries.GaoXingCheng.footprints.widgets'
signing_identity=${GAO_SIGNING_IDENTITY:-A15B2B2D22B018CBC842063C9A8A589946647524}
requirement="identifier \"$bundle_id\" and anchor apple generic and certificate leaf[subject.OU] = \"$team_id\""

fail() { printf '%s\n' "$*" >&2; exit 1; }

require_mac() {
    [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || fail '需要 Apple Silicon Mac 或 arm64 macOS 运行器。'
}

read_version() {
    version=$(tr -d '\r\n' < "$project/VERSION")
    build=$(tr -d '\r\n' < "$project/BUILD")
    [[ "$version" =~ ^[0-9]+\.[0-9]{2}$ && "$build" =~ ^[1-9][0-9]*$ ]] || fail 'VERSION 或 BUILD 格式无效。'
    package_name="$executable-$version.dmg"
}

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }

check_identity() {
    local identities
    identities=$(/usr/bin/security find-identity -v -p codesigning)
    grep -F "$signing_identity" <<< "$identities" | grep -q 'Apple Development:' ||
        fail '原 Apple Development 签名身份和有效私钥需要在当前钥匙串中可用。'
}

check_bundle() {
    local app=$1
    [[ -d "$app" && ! -L "$app" && -f "$app/Contents/Info.plist" ]] || fail "应用包无效：$app"
    [[ "$(plist_value "$app" CFBundleIdentifier)" == "$bundle_id" &&
       "$(plist_value "$app" CFBundleExecutable)" == "$executable" &&
       "$(plist_value "$app" CFBundleIconFile)" == 'AppIcon.icns' &&
       "$(plist_value "$app" CFBundleURLTypes:0:CFBundleURLSchemes:0)" == 'gaoxingcheng' &&
       -s "$app/Contents/Resources/AppIcon.icns" && -s "$app/Contents/Resources/app/index.html" ]] ||
        fail "应用标识或资源不匹配：$app"
    [[ "$(xcrun lipo -archs "$app/Contents/MacOS/$executable")" == arm64 ]] || fail "主程序架构不匹配：$app"
}

check_version() {
    [[ "$(plist_value "$1" CFBundleShortVersionString)" == "$version" &&
       "$(plist_value "$1" CFBundleVersion)" == "$build" ]] || fail "版本或构建号不匹配：$1"
}

check_signature() {
    local app=$1 details entitlements
    /usr/bin/codesign --verify --deep --strict "$app"
    /usr/bin/codesign --verify --strict --test-requirement "=$requirement" "$app"
    details=$(/usr/bin/codesign -dvv "$app" 2>&1)
    entitlements=$(/usr/bin/codesign -d --entitlements :- "$app" 2>/dev/null)
    grep -Fxq "TeamIdentifier=$team_id" <<< "$details" && grep -q '^Authority=Apple Development:' <<< "$details" ||
        fail "签名团队不匹配：$app"
    grep -Fq "<string>$source_group</string>" <<< "$entitlements" || fail "缺少旧足迹共享组权限：$app"
    if [[ "$(plist_value "$app" CFBundleShortVersionString)" == "$version" &&
          "$(plist_value "$app" CFBundleVersion)" == "$build" ]]; then
        grep -Fq "<string>$widget_group</string>" <<< "$entitlements" || fail "缺少搞行程足迹组件共享组权限：$app"
        check_receiver_resources "$app"
        local widget="$app/Contents/PlugIns/GaoXingChengFootprintsWidgets.appex" widget_entitlements
        /usr/bin/codesign --verify --strict \
            --test-requirement "=identifier \"$widget_bundle\" and anchor apple generic and certificate leaf[subject.OU] = \"$team_id\"" "$widget"
        widget_entitlements=$(/usr/bin/codesign -d --entitlements :- "$widget" 2>/dev/null)
        grep -Fq "<string>$widget_group</string>" <<< "$widget_entitlements" || fail "组件共享组权限无效：$widget"
    fi
}

check_receiver_resources() {
    local app=$1 resources="$1/Contents/Resources" widget="$1/Contents/PlugIns/GaoXingChengFootprintsWidgets.appex"
    [[ -s "$resources/Geography.json" && -s "$resources/DatasetManifest.json" && -s "$resources/Geography-LICENSE.txt" &&
       -s "$resources/WorldMaterialsV357.png" && -s "$resources/FoliageV357.png" && -s "$resources/EstateMeadowV352.png" &&
       -s "$resources/FootprintWidgetPlaces.json" && "$(plist_value "$widget" CFBundleIdentifier)" == "$widget_bundle" &&
       "$(plist_value "$widget" CFBundleShortVersionString)" == "$version" && "$(plist_value "$widget" CFBundleVersion)" == "$build" ]] ||
        fail "离线地理、列车资源或足迹组件缺失：$app"
}
