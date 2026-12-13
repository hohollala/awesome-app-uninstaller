#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
swift build -c release
binary_dir=$(swift build -c release --show-bin-path)
app_name=$(plutil -extract CFBundleName raw Packaging/Info.plist)
bundle="$PWD/.build/$app_name.app"
stage=$(mktemp -d "$PWD/.build/AppCleaner-package.XXXXXX")
staged_bundle="$stage/$app_name.app"
previous="$stage/previous.app"
cleanup() {
    if [ -e "$previous" ] && [ ! -e "$bundle" ]; then
        mv "$previous" "$bundle" || return
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

iconset="$stage/AppIcon.iconset"
mkdir -p "$staged_bundle/Contents/MacOS" "$staged_bundle/Contents/Resources" "$iconset"
for size in 16 32 128 256 512; do
    retina_size=$((size * 2))
    sips -z "$size" "$size" Packaging/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina_size" "$retina_size" Packaging/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns --output "$staged_bundle/Contents/Resources/AppIcon.icns" "$iconset"
cp Packaging/Info.plist "$staged_bundle/Contents/Info.plist"
cp "$binary_dir/AppCleaner" "$staged_bundle/Contents/MacOS/AppCleaner"
codesign --force --sign - "$staged_bundle"
codesign --verify --strict "$staged_bundle"
if [ -e "$bundle" ]; then
    mv "$bundle" "$previous"
fi
mv "$staged_bundle" "$bundle"
printf '%s\n' "$bundle"
