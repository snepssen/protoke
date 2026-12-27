#!/bin/bash
# Prepares Developer ID signing and notarization on a hosted Mac, from the secrets of the release
# environment. Without a certificate it does nothing, and the app is signed ad hoc as before.
set -euo pipefail
if [[ -z "${MACOS_CERTIFICATE_P12:-}" ]]; then
    echo "No Developer ID certificate is set up. The app will be signed ad hoc."
    exit 0
fi
: "${MACOS_CERTIFICATE_PASSWORD:?}" "${NOTARY_KEY_P8:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}"
umask 077
work="$(mktemp -d "$RUNNER_TEMP/signing.XXXXXX")"
trap 'rm -rf "$work"' EXIT
keychain="$RUNNER_TEMP/protoke-signing.keychain-db"
password="$(uuidgen)"
printf '%s' "$MACOS_CERTIFICATE_P12" | base64 --decode > "$work/certificate.p12"
printf '%s' "$NOTARY_KEY_P8" > "$work/key.p8"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/certificate.p12" -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" login.keychain-db
identity="$(security find-identity -v -p codesigning "$keychain" | awk '/Developer ID Application/ {print $2; exit}')"
if [[ -z "$identity" ]]; then
    echo "The certificate is not a Developer ID Application certificate." >&2
    exit 1
fi
xcrun notarytool store-credentials protoke-notary --key "$work/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --keychain "$keychain" >/dev/null
{
    echo "PROTOKE_CODESIGN_IDENTITY=$identity"
    echo "PROTOKE_NOTARY_PROFILE=protoke-notary"
    echo "PROTOKE_NOTARY_KEYCHAIN=$keychain"
} >> "$GITHUB_ENV"
echo "Developer ID signing and notarization are ready."
