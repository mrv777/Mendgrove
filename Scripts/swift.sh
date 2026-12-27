#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    build|test|run) ./Scripts/jpeg.sh ;;
esac
mkdir -p .build/cache .build/module-cache
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
flags=()
# Keep the developer's checkout path out of production builds.
if [[ " $* " == *" release "* ]]; then
    flags=(-debug-info-format none -Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcc "-ffile-prefix-map=$PWD=.")
fi
if [[ "${1:-}" == run ]]; then
    shift
    exec /usr/bin/xcrun swift run --disable-sandbox --cache-path "$PWD/.build/cache" "${flags[@]}" "$@"
fi
exec /usr/bin/xcrun swift "$@" --disable-sandbox --cache-path "$PWD/.build/cache" "${flags[@]}"
