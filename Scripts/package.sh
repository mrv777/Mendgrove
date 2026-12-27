#!/bin/zsh
# Assemble a standalone Apple silicon Mac app. No Keychain or developer account is required.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
for asset in .build/Icons/Assets.car .build/Icons/Mendgrove.icns .build/Icons/MendgroveLibrary.icns; do
    if [[ ! -s "$asset" || Design/Mendgrove.icon/Assets/Heartleaf.svg -nt "$asset" || Design/Mendgrove.icon/icon.json -nt "$asset" || Scripts/DocumentIcon.swift -nt "$asset" || Scripts/assets.sh -nt "$asset" ]]; then
        ./Scripts/assets.sh
        break
    fi
done
./Scripts/swift.sh build --arch arm64 -c release -Xswiftc -warnings-as-errors
work="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'if [[ -d "$work" && "$work" == "$PWD/.build/package."* ]]; then /bin/rm -rf -- "$work"; fi' EXIT
bundle="$work/Mendgrove.app"
binary="$bundle/Contents/MacOS/Mendgrove"
archive="$work/Mendgrove-macOS.zip"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$work/verify"
cp Design/Info.plist "$bundle/Contents/"
cp .build/Icons/{Mendgrove.icns,MendgroveLibrary.icns,Assets.car} "$bundle/Contents/Resources/"
cp LICENSE "$bundle/Contents/Resources/LICENSE"
mkdir -p "$bundle/Contents/Resources/JPEG"
cp Design/JPEG/{Attribution.txt,LICENSE.md,README.ijg} "$bundle/Contents/Resources/JPEG/"
plutil -lint "$bundle/Contents/Info.plist"
cp .build/arm64-apple-macosx/release/Mendgrove "$binary"
xcrun strip -x "$binary"
chmod 755 "$binary"
[[ "$(xcrun lipo -archs "$binary")" == arm64 ]] || { echo "Expected an Apple silicon executable." >&2; exit 1; }
codesign --force --sign - --options runtime --timestamp=none "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"
ditto -c -k --keepParent --norsrc "$bundle" "$archive"
ditto -x -k "$archive" "$work/verify"
codesign --verify --deep --strict "$work/verify/Mendgrove.app"
diff -qr "$bundle" "$work/verify/Mendgrove.app"
cmp LICENSE "$work/verify/Mendgrove.app/Contents/Resources/LICENSE"
# Replace only builds of this same bundle. User libraries live in Application Support.
if [[ -e dist/Mendgrove.app ]]; then
    [[ ! -L dist/Mendgrove.app && "$(plutil -extract CFBundleIdentifier raw dist/Mendgrove.app/Contents/Info.plist)" == app.mendgrove.familyhealth ]] || {
        echo "Another product exists at dist/Mendgrove.app. Move it to a different folder first." >&2
        exit 1
    }
    mv dist/Mendgrove.app "$work/previous.bundle"
fi
mv "$bundle" dist/
mv -f "$archive" dist/Mendgrove-macOS.zip
(cd dist && shasum -a 256 Mendgrove-macOS.zip > Mendgrove-macOS.zip.sha256)
xcrun lipo -info dist/Mendgrove.app/Contents/MacOS/Mendgrove
du -sh dist/Mendgrove.app dist/Mendgrove-macOS.zip
echo "Ready in $PWD/dist"
