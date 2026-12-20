#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
architecture="${1:?usage: build-linux-appimage.sh <x64|arm64> <bundle> <output.AppImage>}"
bundle="$(realpath "${2:?missing Flutter bundle}")"
output="$(realpath -m "${3:?missing output AppImage path}")"
case "$architecture" in
  x64)
    appimage_arch=x86_64
    expected_machine=62
    tool_digest=c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d
    ;;
  arm64)
    appimage_arch=aarch64
    expected_machine=183
    tool_digest=620095110d693282b8ebeb244a95b5e911cf8f65f76c88b4b47d16ae6346fcff
    ;;
  *) echo "Unsupported Linux architecture: $architecture" >&2; exit 1 ;;
esac

# Reject missing or mixed-architecture bundles before downloading tools.
python3 - "$bundle" "$expected_machine" <<'PY'
import pathlib
import struct
import sys

bundle = pathlib.Path(sys.argv[1])
for name in ('mithka', 'lib/libflutter_linux_gtk.so', 'lib/libapp.so', 'lib/libtdjson.so'):
    with (bundle / name).open('rb') as binary:
        header = binary.read(20)
    if (len(header) != 20 or header[:6] != b'\x7fELF\x02\x01'
            or struct.unpack_from('<H', header, 18)[0] != int(sys.argv[2])):
        raise SystemExit(f'Wrong ELF architecture: {name}')
if not (bundle / 'data/flutter_assets').is_dir():
    raise SystemExit('Missing Flutter assets')
PY

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
appdir="$work/Mithka.AppDir"
mkdir -p "$appdir/usr/bin" "$(dirname -- "$output")"
cp -a "$bundle/." "$appdir/usr/bin/"
# Flutter resolves data and lib relative to its executable. Keep that layout
# while allowing linuxdeploy to collect plugin and dlopen dependencies in lib.
mv "$appdir/usr/bin/lib" "$appdir/usr/lib"
ln -s ../lib "$appdir/usr/bin/lib"
# Drop unused plugins (including package:jni's libjvm-linked library) and
# strip symbols before linuxdeploy follows their dependencies.
python3 "$repository_root/scripts/prune-desktop-bundle.py" linux "$appdir/usr/bin"
"$repository_root/scripts/check-linux-no-system-ffmpeg.sh" "$appdir"
install -m 0644 \
  "$repository_root/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png" \
  "$work/x.empty.mithka.png"

tool="$work/linuxdeploy-$appimage_arch.AppImage"
curl --fail --location --retry 3 \
  "https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20251107-1/linuxdeploy-$appimage_arch.AppImage" \
  --output "$tool"
printf '%s  %s\n' "$tool_digest" "$tool" | sha256sum --check --status
curl --fail --location --retry 3 \
  'https://raw.githubusercontent.com/linuxdeploy/linuxdeploy-plugin-gtk/7a3fbc31a9e5075073ff8790f26effbac5f84453/linuxdeploy-plugin-gtk.sh' \
  --output "$work/linuxdeploy-plugin-gtk.sh"
printf '%s  %s\n' \
  b0f4cbc684a0103a9651f0955b635eaea0096b3a66c0f5a2c2aa337960375171 \
  "$work/linuxdeploy-plugin-gtk.sh" | sha256sum --check --status
chmod 0755 "$tool" "$work/linuxdeploy-plugin-gtk.sh"

# Explicit --library arguments also collect the dependencies of libraries
# loaded through Dart FFI, which ldd on the launcher alone cannot see.
libraries=()
while IFS= read -r -d '' library; do
  libraries+=(--library "$library")
done < <(find "$appdir/usr/lib" -type f -name '*.so*' -print0)
version="$(sed -nE 's/^version: +([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' "$repository_root/pubspec.yaml")"
test -n "$version"
desktop="$work/x.empty.mithka.desktop"
cp "$repository_root/linux/appimage/x.empty.mithka.desktop" "$desktop"
cat >> "$desktop" <<EOF
X-AppImage-Homepage=https://github.com/TiaraBasori/MithkaX
X-AppImage-Name=Mithka X
X-AppImage-Version=$version
X-AppImage-Arch=$appimage_arch
X-AppImage-UpdateURL=https://github.com/TiaraBasori/MithkaX
EOF
export LDAI_UPDATE_INFORMATION="gh-releases-zsync|TiaraBasori|MithkaX|latest|MithkaX-*-linux-$architecture.AppImage.zsync"
export ARCH="$appimage_arch" OUTPUT="$output" APPIMAGE_EXTRACT_AND_RUN=1
export DEPLOY_GTK_VERSION=3
# Some FFI libraries have no peer-library
# RUNPATH. Resolve those from the bundle while linuxdeploy scans dependencies.
export LD_LIBRARY_PATH="$appdir/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
"$tool" --appdir "$appdir" --executable "$appdir/usr/bin/mithka" \
  "${libraries[@]}" --plugin gtk \
  --desktop-file "$desktop" \
  --icon-file "$work/x.empty.mithka.png" \
  --custom-apprun "$repository_root/linux/appimage/AppRun" --output appimage
# Diagnostics (guarded so they never fail the build): show exactly where the
# produced AppImage and its .zsync landed, and dump the zsync header.
ls -la "$output" "$output.zsync" 2>&1 || true
head -8 "$output.zsync" 2>&1 || true
find "$PWD" "$work" "${RUNNER_TEMP:-/home/runner/work/_temp}" -name "*.zsync" -type f 2>/dev/null || true

# Trace every post-build verification command so a silent set -e failure is
# pinpointed in the CI log.
set -x
test -s "$output"
chmod 0755 "$output"
# appimagetool embeds the update information in the AppImage ELF and writes a
# .zsync, but linuxdeploy can leave that .zsync under a desktop-Name-derived
# name (e.g. Mithka_X-x86_64.AppImage.zsync) in a build directory the upload
# path does not match. First try to relocate a generated .zsync for this
# architecture; if none is reachable, generate the delta-sync metadata
# directly at the uploaded path with zsyncmake (installed on the runner —
# appimagetool logged 'zsyncmake is available'). The update information is
# already embedded in the ELF, so zsyncmake needs only the produced AppImage.
# The update URL itself is verified through the extracted desktop-file
# X-AppImage-* fields below; no FUSE-mounted runtime read is needed.
zsync_file="$output.zsync"
if [[ ! -s "$zsync_file" ]]; then
  found_zsync="$(find "$PWD" "$work" "${RUNNER_TEMP:-/home/runner/work/_temp}" \
    -name '*.zsync' -type f 2>/dev/null \
    | grep -E "($architecture|$appimage_arch)" | head -n 1 || true)"
  if [[ -n "$found_zsync" && "$found_zsync" != "$zsync_file" ]]; then
    mv -f "$found_zsync" "$zsync_file"
  fi
fi
if [[ ! -s "$zsync_file" ]]; then
  zsyncmake -o "$zsync_file" "$output"
fi
test -s "$zsync_file"
if find "$appdir" -name 'libjvm.so*' -print | grep -q .; then
  echo 'The AppImage must not bundle a JVM; package:jni is Android-only' >&2
  exit 1
fi

# linuxdeploy copies whatever the bundle links, so check its output as well.
"$repository_root/scripts/check-linux-no-system-ffmpeg.sh" "$appdir"

# Exercise the produced runtime without requiring FUSE on the CI runner.
mkdir "$work/check"
(cd "$work/check" && "$output" --appimage-extract >/dev/null)
test -x "$work/check/squashfs-root/AppRun"
test -x "$work/check/squashfs-root/usr/bin/mithka"
test -f "$work/check/squashfs-root/usr/bin/lib/libtdjson.so"
test -d "$work/check/squashfs-root/usr/bin/data/flutter_assets"
while IFS= read -r field; do
  grep -Fxq "$field" "$work/check/squashfs-root/x.empty.mithka.desktop"
done < <(grep '^X-AppImage-' "$desktop")
set +x
echo "AppImage created and extracted successfully: $output"
