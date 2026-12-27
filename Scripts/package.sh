#!/bin/zsh
# Assemble a standalone Apple silicon Mac app. No Keychain or developer account is required.
set -euo pipefail
cd "$(dirname "$0")/.."
name=Mendgrove
product=app.mendgrove.familyhealth
output=dist
if [[ $# == 1 && "$1" == --preview ]]; then
    name="Mendgrove Preview"
    product=app.mendgrove.familyhealth.preview
    output=dist/Preview
elif [[ $# != 0 ]]; then
    echo "Usage: ./Scripts/package.sh [--preview]" >&2
    exit 2
fi
[[ ! -L dist && ! -L "$output" ]] || { echo "Expected a local build directory." >&2; exit 1; }
mkdir -p .build "$output"
for asset in .build/Icons/Assets.car .build/Icons/Mendgrove.icns .build/Icons/MendgroveLibrary.icns; do
    if [[ ! -s "$asset" || Design/Mendgrove.icon/Assets/Heartleaf.svg -nt "$asset" || Design/Mendgrove.icon/icon.json -nt "$asset" || Scripts/DocumentIcon.swift -nt "$asset" || Scripts/assets.sh -nt "$asset" ]]; then
        ./Scripts/assets.sh
        break
    fi
done
./Scripts/swift.sh build --arch arm64 -c release -Xswiftc -warnings-as-errors
work="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'if [[ -d "$work" && "$work" == "$PWD/.build/package."* ]]; then /bin/rm -rf -- "$work"; fi' EXIT
bundle="$work/$name.app"
binary="$bundle/Contents/MacOS/Mendgrove"
archiveName="${name// /-}-macOS.zip"
archive="$work/$archiveName"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$work/verify"
info="$bundle/Contents/Info.plist"
cp Design/Info.plist "$info"
if [[ "$output" == dist/Preview ]]; then
    # Separate app identity and settings. Never register the sample viewer as
    # an opener or owner of a real library.
    plutil -replace CFBundleIdentifier -string "$product" "$info"
    plutil -replace CFBundleName -string "$name" "$info"
    plutil -replace CFBundleDisplayName -string "$name" "$info"
    plutil -remove CFBundleDocumentTypes "$info"
    plutil -remove UTExportedTypeDeclarations "$info"
fi
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == "$product" ]] || exit 1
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
codesign --verify --deep --strict "$work/verify/$name.app"
diff -qr "$bundle" "$work/verify/$name.app"
cmp LICENSE "$work/verify/$name.app/Contents/Resources/LICENSE"
# Replace only builds of this same bundle. User libraries live in Application Support.
target="$output/$name.app"
if [[ -e "$target" || -L "$target" ]]; then
    [[ ! -L "$target" && "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" == "$product" ]] || {
        echo "Another product exists at $target. Move it to a different folder first." >&2
        exit 1
    }
    mv "$target" "$work/previous.bundle"
fi
mv "$bundle" "$output/"
mv -f "$archive" "$output/$archiveName"
(cd "$output" && shasum -a 256 "$archiveName" > "$work/result.sha256")
mv -f "$work/result.sha256" "$output/$archiveName.sha256"
xcrun lipo -info "$target/Contents/MacOS/Mendgrove"
du -sh "$target" "$output/$archiveName"
echo "Ready in $PWD/$output"
