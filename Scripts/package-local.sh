#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${MAC_PRODUCTS:?指定 macOS Release 产品目录}"
: "${IOS_PRODUCTS:?指定 iPhoneOS Release 产品目录}"
: "${OUTPUT:?指定新的输出目录}"
git ls-files --error-unmatch project.yml Apps/Main.swift README.md >/dev/null
git diff --quiet || { echo "源码存在未暂存的修改，请先核对暂存区。" >&2; exit 1; }
if [[ -n "$(git ls-files --others --exclude-standard | head -n 1)" ]]; then
  echo "存在未跟踪文件，请先核对源码清单。" >&2
  exit 1
fi
mkdir "$OUTPUT"
output=$(cd "$OUTPUT" && pwd)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app=OmniVideo.app
ditto --norsrc --noextattr --noacl "$MAC_PRODUCTS/$app" "$output/$app"
test "$(lipo -archs "$output/$app/Contents/MacOS/OmniVideo")" = arm64
codesign --verify --strict --deep "$output/$app"
codesign -dv "$output/$app" 2>&1 | grep -F 'Signature=adhoc'
ditto --norsrc --noextattr --noacl "$IOS_PRODUCTS/$app" "$temp/Payload/$app"
for bundle in "$temp/Payload/$app" "$temp/Payload/$app/PlugIns/OmniVideoShare.appex"; do
  plist="$bundle/Info.plist"
  binary="$bundle/$(plutil -extract CFBundleExecutable raw "$plist")"
  test "$(plutil -extract DTPlatformName raw "$plist")" = iphoneos
  test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$(plutil -extract CFBundleShortVersionString raw "$output/$app/Contents/Info.plist")"
  test "$(plutil -extract CFBundleVersion raw "$plist")" = "$(plutil -extract CFBundleVersion raw "$output/$app/Contents/Info.plist")"
  test "$(lipo -archs "$binary")" = arm64
  test ! -e "$bundle/embedded.mobileprovision"
  if codesign -dv "$bundle" 2>/dev/null; then echo "意外发现签名" >&2; exit 1; fi
done
(cd "$temp" && COPYFILE_DISABLE=1 /usr/bin/zip -qryX "$output/OmniVideo-unsigned.ipa" Payload)
unzip -tq "$output/OmniVideo-unsigned.ipa"
git archive --format=zip --output="$output/OmniVideo-source.zip" "$(git write-tree)"
unzip -q "$output/OmniVideo-source.zip" README.md LICENSE UPSTREAMS.md 'Licenses/*' 'docs/*' -d "$output"
(
  cd "$output"
  COPYFILE_DISABLE=1 /usr/bin/zip -qryX OmniVideo-macOS-arm64.zip "$app" README.md LICENSE UPSTREAMS.md Licenses
  unzip -tq OmniVideo-macOS-arm64.zip
  shasum -a 256 OmniVideo-macOS-arm64.zip OmniVideo-unsigned.ipa OmniVideo-source.zip >SHA256SUMS
  shasum -a 256 -c SHA256SUMS
)
ditto --norsrc --noextattr --noacl -c -k --keepParent "$output" "$output.zip"
unzip -tq "$output.zip"
