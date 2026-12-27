#!/bin/zsh
# Build only the static libjpeg API. No Homebrew library or install step.
set -euo pipefail
cd "$(dirname "$0")/.."
version=3.2.1
# GitHub release asset digest, also listed in Homebrew's jpeg-turbo formula.
digest=c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f
target="$PWD/.build/jpeg-$version-arm64-macos15"
cache="$PWD/.build/jpeg-cache"
asset="libjpeg-turbo-$version.tar.gz"

ready() {
    [[ -s "$target/files.sha256" && -s "$target/lib/libjpeg.a" &&
       -s "$target/include/jpeglib.h" && -s "$target/include/jconfig.h" ]] &&
        (cd "$target" && /usr/bin/shasum -a 256 --check --status files.sha256)
}
if ready; then exit 0; fi

# Serialize first builds and release the lock automatically on process exit.
mkdir -p "$cache"
: >> "$cache/build.lock"
zmodload zsh/system
zsystem flock -t 300 -f lock_fd "$cache/build.lock"
if ready; then exit 0; fi

if ! command -v cmake >/dev/null; then
    echo "Building the JPEG decoder needs CMake on PATH and the Xcode command line tools." >&2
    exit 1
fi
work="$(mktemp -d "$PWD/.build/jpeg-work.XXXXXXXX")"
trap 'if [[ -d "$work" && "$work" == "$PWD/.build/jpeg-work."* ]]; then /bin/rm -rf -- "$work"; fi' EXIT

verify() {
    [[ -f "$1" && "$(/usr/bin/shasum -a 256 < "$1" | /usr/bin/cut -d" " -f1)" == "$digest" ]]
}
if ! verify "$cache/$asset"; then
    echo "Fetching the pinned libjpeg-turbo $version source archive…" >&2
    /usr/bin/curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 100 --retry 2 --output "$work/$asset" \
        "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$version/$asset"
    verify "$work/$asset" || { echo "Unexpected checksum for $asset. Build stopped." >&2; exit 1; }
    mv -f "$work/$asset" "$cache/$asset"
fi
/usr/bin/tar -xzf "$cache/$asset" -C "$work"
source_dir="$work/libjpeg-turbo-$version"
build_dir="$work/build"
for notice in LICENSE.md README.ijg; do
    cmp "$source_dir/$notice" "Design/JPEG/$notice"
done

echo "Building libjpeg-turbo $version for arm64 macOS 15…" >&2
export ZERO_AR_DATE=1
export CC="$(xcrun --sdk macosx --find clang)"
log="$cache/cmake.log"
cmake -G 'Unix Makefiles' -S "$source_dir" -B "$build_dir" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)" \
    -DCMAKE_INSTALL_PREFIX="$target" -DCMAKE_BUILD_TYPE=Release -DBUILD=20261026 \
    -DENABLE_STATIC=ON -DENABLE_SHARED=OFF -DWITH_JPEG8=ON -DWITH_SIMD=ON \
    -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF > "$log" 2>&1 ||
    { cat "$log" >&2; exit 1; }
cmake --build "$build_dir" --target jpeg-static --parallel 6 >> "$log" 2>&1 ||
    { tail -50 "$log" >&2; exit 1; }
archive="$build_dir/libjpeg.a"
[[ "$(xcrun lipo -archs "$archive")" == arm64 ]] || { echo "Expected arm64 libjpeg." >&2; exit 1; }
xcrun otool -l "$archive" | awk '$1=="minos" { seen=1; if ($2 != 15) bad=1 } END { exit (!seen || bad) }' ||
    { echo "Expected libjpeg targeting macOS 15." >&2; exit 1; }

mkdir -p "$target/include" "$target/lib"
cp "$source_dir"/src/{jpeglib,jmorecfg,jerror}.h "$build_dir/jconfig.h" "$target/include/"
mv -f "$archive" "$target/lib/libjpeg.a"
(cd "$target" && /usr/bin/shasum -a 256 lib/libjpeg.a include/*.h) > "$work/files.sha256"
mv -f "$work/files.sha256" "$target/files.sha256"
