#!/usr/bin/env bash
# Builds SolidCraft's engine for iPad, the Swift bindings and the XCFramework.
# Run on a Mac with Xcode, rustup and XcodeGen (brew install xcodegen).
#
#   scripts/build-ios.sh                    # day to day: simulator only, fast profile
#   TARGETS=device scripts/build-ios.sh     # your iPad only
#   TARGETS="sim device" PROFILE=release scripts/build-ios.sh   # both, fully optimised
#
#   PROFILE   ipad-dev (default): optimised, no LTO, so a change to the bridge rebuilds in
#             about a minute instead of re-running LTO over the whole engine.
#             release: thin LTO, smaller and faster; for the build you install and keep.
#             dev: the least optimised, rarely worth it (the kernel is very slow at opt-level 0/1).
#   TARGETS   any of: sim device (default: sim)
#   BINDINGS  auto (default): regenerate the Swift bindings only when the bridge's source
#             changed, since that needs a third, host build. always / never.
#   XCODEGEN  1 to regenerate ios/CraftPad.xcodeproj. Off by default once it exists,
#             because regenerating drops settings made in Xcode (the signing team).
#
# Out: build/CraftPadCore.xcframework, ios/Generated/solidcraft_ffi.swift
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${PROFILE:-ipad-dev}"
TARGETS="${TARGETS:-sim}"
BINDINGS="${BINDINGS:-auto}"
OUT_DIR=$([ "$PROFILE" = dev ] && echo debug || echo "$PROFILE")
LIB=libsolidcraft_ffi.a
export IPHONEOS_DEPLOYMENT_TARGET=17.0

if [ ! -d solidcraft/crates/engine ]; then
  echo "SolidCraft's source is missing: run scripts/fetch-solidcraft.sh first" >&2
  exit 1
fi

triple() {
  case "$1" in
    sim) echo aarch64-apple-ios-sim ;;
    device) echo aarch64-apple-ios ;;
    *) echo "unknown target '$1' (use sim or device)" >&2; exit 1 ;;
  esac
}

# 1. The engine as a static library for each target asked for.
XCF_ARGS=()
for t in $TARGETS; do
  target=$(triple "$t")
  rustup target add "$target" >/dev/null
  echo "==> engine for $target ($PROFILE)"
  # Only the static library: the cdylib in Cargo.toml is for the host's bindgen step.
  cargo rustc -p solidcraft-ffi --profile "$PROFILE" --target "$target" --lib --crate-type staticlib
  XCF_ARGS+=(-library "target/$target/$OUT_DIR/$LIB" -headers build/headers)
done

# 2. Swift bindings, read from a host build of the same crate (library mode). Skipped when the
#    bridge's source is what the current bindings were made from.
STAMP=build/bindings.stamp
# The root manifest and lockfile count too: a changed uniffi version or a different
# solidcraft revision can change the generated bindings even when the bridge source did not.
SOURCE_HASH=$(cat Cargo.toml Cargo.lock crates/solidcraft-ffi/Cargo.toml crates/solidcraft-ffi/build.rs crates/solidcraft-ffi/src/*.rs crates/uniffi-bindgen/Cargo.toml crates/uniffi-bindgen/src/*.rs | shasum | cut -d' ' -f1)
need_bindings=1
if [ "$BINDINGS" = never ]; then
  need_bindings=0
elif [ "$BINDINGS" = auto ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$SOURCE_HASH" ] \
     && [ -f build/headers/module.modulemap ] && [ -f ios/Generated/solidcraft_ffi.swift ]; then
  need_bindings=0
  echo "==> Swift bindings unchanged, skipped (BINDINGS=always to force)"
fi
if [ "$need_bindings" = 1 ]; then
  echo "==> Swift bindings"
  cargo rustc -p solidcraft-ffi --profile "$PROFILE" --lib --crate-type cdylib
  case "$(uname)" in
    Darwin) HOST_LIB="target/$OUT_DIR/libsolidcraft_ffi.dylib" ;;
    *) HOST_LIB="target/$OUT_DIR/libsolidcraft_ffi.so" ;;
  esac
  if [ ! -f "$HOST_LIB" ]; then
    echo "no host library at $HOST_LIB" >&2
    exit 1
  fi
  rm -rf build/bindings && mkdir -p build/bindings build/headers ios/Generated
  cargo run --release -p uniffi-bindgen -- generate --library "$HOST_LIB" --language swift --out-dir build/bindings
  # The XCFramework carries the C header and its module map (named module.modulemap, as Xcode
  # looks for it); the Swift file is compiled into the app.
  cp build/bindings/solidcraft_ffiFFI.h build/headers/
  cp build/bindings/solidcraft_ffiFFI.modulemap build/headers/module.modulemap
  cp build/bindings/solidcraft_ffi.swift ios/Generated/
  echo "$SOURCE_HASH" > "$STAMP"
fi
if [ ! -f build/headers/module.modulemap ] || [ ! -f ios/Generated/solidcraft_ffi.swift ]; then
  echo "Swift bindings or C headers are missing (BINDINGS=never cannot skip generating them the first time, or after a clean build/); rerun without BINDINGS=never" >&2
  exit 1
fi

# 3. One XCFramework with the targets built.
echo "==> XCFramework ($TARGETS)"
rm -rf build/CraftPadCore.xcframework
xcodebuild -create-xcframework "${XCF_ARGS[@]}" -output build/CraftPadCore.xcframework >/dev/null

# Signed with your own development certificate, so Xcode can tell if the framework it links
# changes under it (otherwise it warns: "CraftPadCore.xcframework is unsigned"). The library is
# static and ends up inside the app, which Xcode signs anyway: this only quiets that check.
# SIGN_IDENTITY="Apple Development: …" picks one; otherwise the first Apple Development
# certificate belonging to DEVELOPMENT_TEAM (from the environment or ios/Local.xcconfig) is
# used. Without a team it falls back to the first Apple Development certificate. The step is
# skipped if there is no matching certificate.
# SIGN_IDENTITY may be a name or a SHA-1 hash. Picked from the keychain by hash, as the same
# certificate installed twice makes its name ambiguous to codesign.
TEAM="${DEVELOPMENT_TEAM:-}"
if [ -z "$TEAM" ] && [ -f ios/Local.xcconfig ]; then
  TEAM=$(awk -F= '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' ios/Local.xcconfig)
fi
identity_for_team() {
  if [ -z "$1" ]; then
    security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: / { print $2; exit }'
    return 0
  fi
  # The team is the certificate's OU (the name in parentheses is the individual ID, not
  # the team): dump the Apple Development certificates by SHA-1 and match the subject.
  local tmp hash ou
  tmp=$(mktemp -d)
  security find-certificate -a -Z -p -c "Apple Development" 2>/dev/null | awk -v dir="$tmp" '
    /^SHA-1 hash: / { hash=$3; file=dir "/" hash ".pem"; next }
    file != "" { print > file }
    /^-----END CERTIFICATE-----/ { close(file); file="" }'
  security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: / { print $2 }' | while read -r hash; do
    [ -f "$tmp/$hash.pem" ] || continue
    ou=$(openssl x509 -in "$tmp/$hash.pem" -noout -subject -nameopt RFC2253 2>/dev/null | sed -n 's/.*OU=\([^,]*\).*/\1/p')
    if [ "$ou" = "$1" ]; then echo "$hash"; break; fi
  done
  rm -rf "$tmp"
}
SIGN_IDENTITY="${SIGN_IDENTITY:-$(identity_for_team "$TEAM" || true)}"
if [ -n "$SIGN_IDENTITY" ]; then
  echo "==> signing the XCFramework ($SIGN_IDENTITY)"
  codesign --force --timestamp=none --sign "$SIGN_IDENTITY" build/CraftPadCore.xcframework
elif [ -n "$TEAM" ]; then
  echo "==> no Apple Development certificate for team $TEAM found: XCFramework left unsigned (set SIGN_IDENTITY to pick one)"
else
  echo "==> no Apple Development certificate found: XCFramework left unsigned (only a warning)"
fi

# 4. The Xcode project, only the first time (or when asked).
if [ ! -d ios/CraftPad.xcodeproj ] || [ "${XCODEGEN:-0}" = 1 ]; then
  echo "==> Xcode project"
  (cd ios && xcodegen generate)
fi
case " $TARGETS " in
  *" device "*) ;;
  *) echo "Nota: el XCFramework solo trae el simulador; para compilar en un iPad usa TARGETS=\"sim device\" scripts/build-ios.sh" ;;
esac
echo "Done. In Xcode, run on the $( [ "$TARGETS" = device ] && echo iPad || echo "target you built" )."
