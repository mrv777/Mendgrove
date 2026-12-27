#!/bin/zsh
# Compile the layered icon and its older macOS fallback with Apple's own renderer.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/Icons .build/module-cache
work="$(mktemp -d "$PWD/.build/brand.XXXXXXXX")"
trap 'if [[ -d "$work" && "$work" == "$PWD/.build/brand."* ]]; then /bin/rm -rf -- "$work"; fi' EXIT
xcrun actool --output-format human-readable-text --warnings --notices \
    --app-icon Mendgrove --output-partial-info-plist "$work/Partial.plist" \
    --target-device mac --minimum-deployment-target 15.0 --platform macosx \
    --compile "$work" "$PWD/Design/Mendgrove.icon"

# Finder needs a separate document icon, with custom art for small list sizes.
xcrun swift -module-cache-path "$PWD/.build/module-cache" Scripts/DocumentIcon.swift \
    Design/Mendgrove.icon/Assets/Heartleaf.svg "$work/MendgroveLibrary.iconset"
/usr/bin/iconutil -c icns -o "$work/MendgroveLibrary.icns" "$work/MendgroveLibrary.iconset"
for asset in Assets.car Mendgrove.icns MendgroveLibrary.icns; do
    test -s "$work/$asset"
done
for key in CFBundleIconFile CFBundleIconName; do
    test "$(plutil -extract "$key" raw "$work/Partial.plist")" = "$(plutil -extract "$key" raw Design/Info.plist)"
done
test "$(plutil -extract CFBundleDocumentTypes.0.CFBundleTypeIconFile raw Design/Info.plist)" = MendgroveLibrary.icns
test "$(plutil -extract UTExportedTypeDeclarations.0.UTTypeIcons.UTTypeIconName raw Design/Info.plist)" = MendgroveLibrary
mv -f "$work"/{Assets.car,Partial.plist,Mendgrove.icns,MendgroveLibrary.icns} .build/Icons/
