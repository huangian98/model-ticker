#!/bin/sh
set -eu

cd "$(dirname "$0")"
case "${1:-}" in
    ""|--open) ;;
    *) echo "Usage: ./build-app.sh [--open]" >&2; exit 2 ;;
esac

mkdir -p .build/module-cache
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
swift build --configuration release --manifest-cache local
product=$(swift build --configuration release --manifest-cache local --show-bin-path)
app="$PWD/dist/Model Ticker.app"
iconset="$PWD/.build/GatewayQuoter.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$iconset"
cp "$product/GatewayQuoter" "$app/Contents/MacOS/GatewayQuoter"

for size in 16 32 128 256 512; do
    retina=$((size * 2))
    sips -z "$size" "$size" Assets/GatewayQuoter.png \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina" "$retina" Assets/GatewayQuoter.png \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/GatewayQuoter.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>GatewayQuoter</string>
    <key>CFBundleIdentifier</key>
    <string>local.gateway-quoter</string>
    <key>CFBundleName</key>
    <string>Model Ticker</string>
    <key>CFBundleDisplayName</key>
    <string>Model Ticker</string>
    <key>CFBundleIconFile</key>
    <string>GatewayQuoter.icns</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.5</string>
    <key>CFBundleVersion</key>
    <string>10</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
printf '%s\n' "$app"
if [ "${1:-}" = "--open" ]; then
    open "$app"
fi
