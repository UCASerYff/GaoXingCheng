#!/bin/bash
set -euo pipefail
umask 077
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_mac
read_version
launch=true
case "$#:${1:-}" in
    0:) ;;
    1:--no-launch) launch=false ;;
    *) fail '用法：bash mac/install.sh [--no-launch]' ;;
esac

destination="/Applications/$app_name.app"
package="$project/Release/$package_name"
registration='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
[[ -x "$registration" && -f "$package" && -f "$package.sha256" ]] || fail '需要正式 DMG、同名 SHA-256 与 LaunchServices。'
expected_hash=$(awk 'NR == 1 && NF == 2 {print $1}' "$package.sha256")
actual_hash=$(shasum -a 256 "$package" | awk '{print $1}')
[[ "$expected_hash" =~ ^[[:xdigit:]]{64}$ && "$actual_hash" == "$expected_hash" ]] || fail 'DMG 校验失败。'

require_closed() {
    if pgrep -x "$executable" >/dev/null; then fail '请先从菜单栏完全退出搞行程。'; fi
}

data_state() {
    local directory="$HOME/Library/Application Support/GaoSeries/$executable"
    local library="$directory/library.json"
    if [[ -e "$directory" || -L "$directory" ]]; then
        [[ -d "$directory" && ! -L "$directory" && -f "$library" && ! -L "$library" && -r "$library" ]] ||
            fail '现用资料目录的主资料不可读。'
        shasum -a 256 "$library" | awk '{print $1}'
    else
        printf '%s\n' absent
    fi
}

require_closed
before=$(data_state)
lock=/Applications/.GaoXingCheng-install.lock
mkdir "$lock" || fail '另一个安装正在使用搞行程目标。'
work=''
mounted=false
cleanup() {
    local status=$?
    trap - EXIT
    if $mounted && ! hdiutil detach -quiet "$work/Mount.noindex"; then
        printf '%s\n' "镜像无法卸载，暂存目录：$work" >&2
        rmdir "$lock"
        exit 1
    fi
    if [[ -n "$work" ]]; then rm -rf -- "$work" || status=1; fi
    rmdir "$lock" || status=1
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
work=$(mktemp -d /Applications/.GaoXingCheng-install.noindex.XXXXXXXX)
mount="$work/Mount.noindex"
original="$mount/$app_name.app"
candidate="$work/New.noindex/$app_name.app"
mkdir -p "$mount" "$(dirname "$candidate")" "$work/cache"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$package"
mounted=true
check_bundle "$original"
check_version "$original"
check_signature "$original"
ditto "$original" "$candidate"
check_bundle "$candidate"
check_version "$candidate"
check_signature "$candidate"
"$registration" -u "$original" >/dev/null 2>&1 || true
hdiutil detach -quiet "$mount"
mounted=false

require_closed
if [[ -e "$destination" || -L "$destination" ]]; then
    check_bundle "$destination"
    check_signature "$destination"
    installed=$(plist_value "$destination" CFBundleVersion)
    [[ "$installed" =~ ^[1-9][0-9]*$ ]] && (( installed <= build )) || fail '已安装构建号无效或较新。'
    GAO_MAC_INSTALL_SOURCE="$candidate" GAO_MAC_INSTALL_TARGET="$destination" xcrun swift -module-cache-path "$work/cache" -e '
import Darwin
import Foundation
let environment = ProcessInfo.processInfo.environment
guard let source = environment["GAO_MAC_INSTALL_SOURCE"], let target = environment["GAO_MAC_INSTALL_TARGET"] else { exit(1) }
if renamex_np(source, target, UInt32(RENAME_SWAP)) != 0 { perror("renamex_np"); exit(1) }
' || fail '无法原子替换搞行程。'
    rm -rf -- "$candidate"
else
    mv "$candidate" "$destination"
fi

check_signature "$destination"
check_version "$destination"
[[ "$(data_state)" == "$before" ]] || fail '安装后现用资料有所变化。'
"$registration" -f "$destination"
registered=$(xcrun swift -module-cache-path "$work/cache" -e '
import AppKit
print(Set(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.gaoseries.GaoXingCheng").map { $0.standardizedFileURL.path }).sorted().joined(separator: "\n"))
')
[[ "$registered" == "$destination" ]] || fail "LaunchServices 入口仍需核对：$registered"
mdimport "$destination"
for ((attempt = 0; attempt < 10; attempt++)); do
    indexed=$(mdfind "kMDItemCFBundleIdentifier == '$bundle_id'")
    if [[ "$indexed" == "$destination" ]]; then
        printf '%s\n' "已安装 ${destination}，V${version}，构建 ${build}。"
        if $launch; then open "$destination"; fi
        exit 0
    fi
    sleep 2
done
fail "已安装，Spotlight 入口仍需核对：$indexed"
