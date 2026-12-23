#!/usr/bin/env bash
# Build the disc-free Linux AppImage: it carries none of the game's code and
# reads it from the player's own disc while playing. No disc is needed to build.
#
# Run on Ubuntu 24.04 (a distrobox or CI runner) with the build dependencies
# installed. Test the result on a normal desktop, not inside the container,
# which may have no GPU driver.
#
# Usage: scripts/package_appimage.sh [--clean]
# Writes: dist/VagrantStory_Recompiled-<VERSION>-x86_64.AppImage
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build-appimage"
TOOLS="${XDG_CACHE_HOME:-$HOME/.cache}/vs-appimage-tools"
EXE_NAME="VagrantStory_Recompiled"
# Not "VagrantStoryRecompiled": that folder belongs to builds made with the
# game code compiled in, and the two must not overwrite each other.
APP_ID="VagrantStoryRecompiledDiscFree"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

case "${1:-}" in
  --clean) rm -rf "$BUILD";;
  "") ;;
  *) die "unknown option: $1";;
esac
for t in git cmake ninja gcc g++ curl sha256sum file; do
  command -v "$t" >/dev/null || die "missing $t"
done
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"

bash "$ROOT/scripts/apply_patches.sh"
cmake -S "$ROOT" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DPSXRECOMP_DISC_CODE=ON -DPSX_DEBUG_TOOLS=OFF -DVS_PGXP_HOOKS=ON
cmake --build "$BUILD" -j "$(nproc)"
[[ -x "$BUILD/$EXE_NAME" ]] || die "build produced no $EXE_NAME"

fetch() {  # url sha256 dest
  if [[ ! -f "$3" ]] || ! echo "$2  $3" | sha256sum -c --status; then
    curl -fL --retry 3 -o "$3.part" "$1"
    echo "$2  $3.part" | sha256sum -c --status || die "checksum mismatch for $1"
    mv "$3.part" "$3"; chmod +x "$3"
  fi
}
mkdir -p "$TOOLS"
# Same pinned versions and digests psxrecomp's own AppImage packager uses.
LINUXDEPLOY="$TOOLS/linuxdeploy-x86_64.AppImage"
APPIMAGETOOL="$TOOLS/appimagetool-x86_64.AppImage"
fetch https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20251107-1/linuxdeploy-x86_64.AppImage \
  c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d "$LINUXDEPLOY"
fetch https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
  ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0 "$APPIMAGETOOL"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
APPDIR="$WORKDIR/AppDir"
DATA="$APPDIR/usr/share/$APP_ID"
mkdir -p "$APPDIR/usr/bin" "$DATA/mods/texture-packs" "$DATA/licenses"
install -m 0755 "$BUILD/$EXE_NAME" "$APPDIR/usr/bin/$EXE_NAME"

# Copy by name only. A build folder that has been played holds saves, settings,
# texture dumps and overlay captures (bytes from the disc), none of which ship.
for item in assets bios psx_game_version.txt; do
  cp -a "$BUILD/$item" "$DATA/"
done
# The launcher writes into game.toml when the game is run from the checkout, so
# ship the committed configs, not the working copies.
for item in game.toml game_options.toml; do
  git -C "$ROOT" show "HEAD:$item" > "$DATA/$item"
done
cp -a "$BUILD/mods/README.md" "$BUILD/mods/bundled" "$DATA/mods/"

cp "$ROOT"/psxrecomp/runtime/licenses/* "$DATA/licenses/"
cp "$ROOT/psxrecomp/THIRD_PARTY_ATTRIBUTION.md" "$DATA/licenses/"
cp "$ROOT/psxrecomp/LICENSE" "$DATA/licenses/psxrecomp-LICENSE"
cp "$ROOT/recomp-ui/LICENSE" "$DATA/licenses/recomp-ui-LICENSE"

{ git -C "$ROOT" rev-parse HEAD; date -u +%Y%m%dT%H%M%SZ; } > "$DATA/.build-id"
# SDL resolves UI resources from the real ELF's directory.
ln -s "../share/$APP_ID/assets" "$APPDIR/usr/bin/assets"

cat > "$APPDIR/AppRun" <<APPRUN
#!/bin/sh
# The runtime keeps settings, memory cards, save states and caches next to its
# executable, and an AppImage is read-only. So the game runs from a writable
# folder: shipped files are copied there when this AppImage is new, user files
# are left alone, and the binary is linked in on each launch.
set -e
HERE="\$(dirname "\$(readlink -f "\$0")")"
GAME_DIR="\${VS_GAME_DIR:-\${XDG_DATA_HOME:-\$HOME/.local/share}/$APP_ID}"
mkdir -p "\$GAME_DIR"
PAYLOAD="\$HERE/usr/share/$APP_ID"
if ! cmp -s "\$PAYLOAD/.build-id" "\$GAME_DIR/.build-id"; then
  cp -R "\$PAYLOAD/." "\$GAME_DIR/"
  chmod -R u+w "\$GAME_DIR"
fi
ln -sfn "\$HERE/usr/bin/$EXE_NAME" "\$GAME_DIR/$EXE_NAME"
# File pickers (zenity/kdialog) are host programs: give them the host's paths.
export RECOMP_HOST_LD_LIBRARY_PATH="\${LD_LIBRARY_PATH:-}"
# With APPIMAGE unset the runtime anchors on argv[0], the game folder.
unset APPIMAGE
cd "\$GAME_DIR"
exec "\$GAME_DIR/$EXE_NAME" "\$@"
APPRUN
chmod 0755 "$APPDIR/AppRun"

cat > "$APPDIR/$APP_ID.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Vagrant Story Recompiled
Comment=Native PC port of Vagrant Story (needs your own disc)
Exec=$EXE_NAME
Icon=$APP_ID
Categories=Game;RolePlaying;
Terminal=false
DESKTOP
cp "$BUILD/assets/psxrecomp.png" "$APPDIR/$APP_ID.png"
ln -s "$APP_ID.png" "$APPDIR/.DirIcon"

NO_STRIP=1 "$LINUXDEPLOY" --appimage-extract-and-run --appdir "$APPDIR" \
  --executable "$APPDIR/usr/bin/$EXE_NAME" \
  --desktop-file "$APPDIR/$APP_ID.desktop" --icon-file "$APPDIR/$APP_ID.png" >/dev/null
grep -q VS_GAME_DIR "$APPDIR/AppRun" || die "AppRun was replaced"
if env -u LD_LIBRARY_PATH ldd "$APPDIR/usr/bin/$EXE_NAME" | grep 'not found'; then
  die "unresolved libraries in the packaged binary"
fi

mkdir -p "$ROOT/dist"
OUTFILE="$ROOT/dist/$EXE_NAME-$VERSION-x86_64.AppImage"
rm -f "$OUTFILE"
ARCH=x86_64 "$APPIMAGETOOL" --appimage-extract-and-run --no-appstream "$APPDIR" "$OUTFILE" >/dev/null
chmod 0755 "$OUTFILE"
echo "Done: $OUTFILE"
