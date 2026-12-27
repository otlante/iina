#!/bin/bash
# Package a GPU Next render-API build of libmpv into a locally built IINA.app.
set -euo pipefail

if [[ $# != 2 ]]; then
  printf 'Usage: %s <built IINA.app> <GPU Next libmpv.2.dylib>\n' "$0" >&2
  exit 2
fi

app=$1
renderer=$2
frameworks="$app/Contents/Frameworks"
plist="$app/Contents/Info.plist"
[[ -f "$frameworks/libmpv.2.dylib" && -f "$renderer" && -f "$plist" ]]

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
library="$stage/libmpv.2.dylib"
cp -L "$renderer" "$library"
chmod u+w "$library"
install_name_tool -id @rpath/libmpv.2.dylib "$library"

# Reuse the bundled FFmpeg and libplacebo. Loading a second copy of FFmpeg
# under a Homebrew path makes its Objective-C classes collide at runtime.
while IFS= read -r dependency; do
  name=${dependency##*/}
  if [[ ! -f "$frameworks/$name" ]]; then
    case "$name" in
      libjpeg.8.dylib | libvulkan.1.dylib)
        cp -L "$dependency" "$stage/$name"
        chmod u+w "$stage/$name"
        install_name_tool -id "@rpath/$name" "$stage/$name"
        ;;
      *)
        printf 'Missing bundled dependency: %s\n' "$name" >&2
        exit 1
        ;;
    esac
  fi
  install_name_tool -change "$dependency" "@rpath/$name" "$library"
done < <(otool -L "$renderer" | tail -n +3 | awk '$1 ~ /^\/opt\/homebrew\// {print $1}')

for dylib in "$stage/"*.dylib; do
  cp -f "$dylib" "$frameworks/"
done
plutil -replace IINALocalDolbyVisionRenderer -bool YES "$plist"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
