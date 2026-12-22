#!/bin/zsh
set -eu
cd "${0:A:h}"
build_args=(-c release)
if [[ "${1:-}" == "--universal" ]]; then
  build_args+=(--arch arm64 --arch x86_64)
fi
swift build "${build_args[@]}"
app="$PWD/.build/agys.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$PWD/Resources/AppIcon.icns" "$PWD/Resources/MenuBarLogo.png" "$app/Contents/Resources/"
bin_path="$(swift build "${build_args[@]}" --show-bin-path)"
cp "$bin_path/agys" "$app/Contents/MacOS/agys"
cp "$bin_path/agys-cli" "$app/Contents/MacOS/agys-cli"
cat > "$app/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.gongchunru.agys</string>
<key>CFBundleName</key><string>agys</string>
<key>CFBundleExecutable</key><string>agys</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>34</string>
<key>CFBundleShortVersionString</key><string>0.8.10</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/agys-cli"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
