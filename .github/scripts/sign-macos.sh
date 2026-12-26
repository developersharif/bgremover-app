#!/usr/bin/env bash
# Signs, notarizes, staples and packs the macOS app of BG Remover Studio, with Apple's own tools only.
#   sign-macos.sh check-secrets               all Apple secrets or none; writes signed=true|false to $GITHUB_OUTPUT
#   sign-macos.sh create-keychain             a temporary keychain with the certificate and the notary login
#   sign-macos.sh pack <app> <folder> <name>  → <name>.dmg, and <name>.app.tar.gz for the updater if signed
#   sign-macos.sh delete-keychain
# `pack` signs with SIGN_IDENTITY and the notary profile NOTARY_PROFILE (in NOTARY_KEYCHAIN, else the login
# keychain); without SIGN_IDENTITY it makes an ad-hoc signed DMG. It never prints a secret.
set -euo pipefail
secrets=(APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD APPLE_ID APPLE_PASSWORD APPLE_TEAM_ID)
keychain="${RUNNER_TEMP:-/nonexistent}/studio-signing.keychain-db"
# Apple's public intermediate certificate (www.apple.com/certificateauthority), which issued ours: without it codesign can't build the chain.
intermediate="$(cd "$(dirname "$0")" && pwd)/../macos/DeveloperIDG2CA.cer"
intermediate_sha256=f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a

fail() { echo "::error::$1" >&2; exit 1; }

check_secrets() {
  local set=() missing=() name
  for name in "${secrets[@]}"; do
    if [ -n "${!name:-}" ]; then set+=("$name"); else missing+=("$name"); fi
  done
  if [ "${#set[@]}" -eq 0 ]; then
    echo "::warning::No Apple secrets: the macOS app isn't signed or notarized"
    echo "signed=false" >> "${GITHUB_OUTPUT:-/dev/null}"
  elif [ "${#missing[@]}" -gt 0 ]; then
    fail "Some Apple secrets are set, but not: ${missing[*]}"
  else
    echo "signed=true" >> "${GITHUB_OUTPUT:-/dev/null}"
  fi
}

create_keychain() {
  local pass p12 identity
  pass=$(openssl rand -hex 24)
  p12="$RUNNER_TEMP/studio-certificate.p12"
  trap 'rm -f "$RUNNER_TEMP/studio-certificate.p12"' EXIT
  security create-keychain -p "$pass" "$keychain"
  security set-keychain-settings -lut 5400 "$keychain"
  security unlock-keychain -p "$pass" "$keychain"
  shasum -a 256 -c - > /dev/null <<< "$intermediate_sha256  $intermediate" || fail "Not Apple's intermediate certificate"
  security import "$intermediate" -k "$keychain" > /dev/null
  (umask 077 && base64 -D <<< "$APPLE_CERTIFICATE" > "$p12")
  security import "$p12" -k "$keychain" -f pkcs12 -P "$APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign > /dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$keychain" > /dev/null
  security list-keychains -d user -s "$keychain" login.keychain-db
  identity=$(security find-identity -v -p codesigning "$keychain" \
    | awk -v team="($APPLE_TEAM_ID)\"" '/"Developer ID Application: / && index($0, team) {print $2}')
  [[ "$identity" =~ ^[0-9A-F]{40}$ ]] || fail "The certificate must hold one valid Developer ID Application identity of the team"
  xcrun notarytool store-credentials studio --keychain "$keychain" \
    --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_PASSWORD" > /dev/null
  { echo "SIGN_IDENTITY=$identity"; echo "NOTARY_PROFILE=studio"; echo "NOTARY_KEYCHAIN=$keychain"; } >> "$GITHUB_ENV"
}

delete_keychain() {
  rm -f "$RUNNER_TEMP/studio-certificate.p12"
  [ ! -e "$keychain" ] || security delete-keychain "$keychain"
}

notarize() { # <zip or dmg>
  local login=(--keychain-profile "$NOTARY_PROFILE") result id status
  [ -z "${NOTARY_KEYCHAIN:-}" ] || login+=(--keychain "$NOTARY_KEYCHAIN")
  result=$(xcrun notarytool submit "$1" "${login[@]}" --wait --timeout 45m --output-format json) || true
  id=$(plutil -extract id raw -o - - <<< "$result" 2> /dev/null) || fail "Apple's notary service took no upload"
  status=$(plutil -extract status raw -o - - <<< "$result" 2> /dev/null) || status=unknown
  echo "Notarization of $(basename "$1"): $status ($id)"
  if [ "$status" != Accepted ]; then
    xcrun notarytool log "$id" "${login[@]}" || true
    fail "Apple didn't accept $(basename "$1")"
  fi
}

pack() { # <app> <folder> <name>
  local app=$1 out=$2 name=$3 work stage options
  work=$(mktemp -d)
  mkdir -p "$out"
  if [ -n "${SIGN_IDENTITY:-}" ]; then
    # No entitlements: none was needed (studio's ADR-0038).
    options=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
    codesign "${options[@]}" "$app"
    codesign --verify --deep --strict --verbose=2 "$app"
    ditto -c -k --keepParent "$app" "$work/app.zip"
    notarize "$work/app.zip"
    xcrun stapler staple -q "$app"
    xcrun stapler validate "$app"
    spctl -a -vvv -t exec "$app"
    # The updater replaces the whole .app with this one. No ._ files: they'd break its signature.
    COPYFILE_DISABLE=1 tar --no-xattrs -C "$(dirname "$app")" -czf "$out/$name.app.tar.gz" "$(basename "$app")"
    mkdir "$work/unpacked"
    tar -C "$work/unpacked" -xzf "$out/$name.app.tar.gz"
    codesign --verify --deep --strict "$work/unpacked/$(basename "$app")"
    xcrun stapler validate -q "$work/unpacked/$(basename "$app")"
  else
    codesign --force --sign - "$app"
  fi
  stage="$work/dmg"
  mkdir "$stage"
  ditto "$app" "$stage/$(basename "$app")"
  ln -s /Applications "$stage/Applications"
  hdiutil create -quiet -volname "$(basename "$app" .app)" -srcfolder "$stage" -fs HFS+ -format UDZO "$out/$name.dmg"
  if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --timestamp --sign "$SIGN_IDENTITY" "$out/$name.dmg"
    notarize "$out/$name.dmg"
    xcrun stapler staple -q "$out/$name.dmg"
    xcrun stapler validate "$out/$name.dmg"
    spctl -a -vvv -t open --context context:primary-signature "$out/$name.dmg"
  fi
  rm -rf "$work"
}

case "${1:-}" in
  check-secrets) check_secrets ;;
  create-keychain) create_keychain ;;
  pack) pack "$2" "$3" "$4" ;;
  delete-keychain) delete_keychain ;;
  *) fail "Unknown command" ;;
esac
