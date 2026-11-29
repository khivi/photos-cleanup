#!/usr/bin/env bash
# Fail when a signing credential expires within DAYS (default 30).
#   scripts/check-expiry.sh [<signed .app>]
# Checks the App Store provisioning profile and its Apple Distribution certificate,
# and, given an app, the certificate that signed it (Developer ID for a release).
set -euo pipefail
cd "$(dirname "$0")/.."
profile=${PROFILE:-Sources/PhotosCleanupApp/AppStore.provisionprofile}
days=${DAYS:-30}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

check_cert() { # <name> <DER file>
  local end
  end=$(openssl x509 -inform der -noout -enddate -in "$2" | cut -d= -f2)
  if openssl x509 -inform der -noout -checkend $((days * 86400)) -in "$2" >/dev/null; then
    echo "ok: $1 expires $end"
  else
    echo "::error::$1 expires $end, within $days days"
    fail=1
  fi
}

security cms -D -i "$profile" >"$tmp/profile.plist"
end=$(plutil -extract ExpirationDate raw "$tmp/profile.plist")
if [ "$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$end" +%s)" -gt $(($(date +%s) + days * 86400)) ]; then
  echo "ok: provisioning profile expires $end"
else
  echo "::error::provisioning profile expires $end, within $days days"
  fail=1
fi
plutil -extract DeveloperCertificates.0 raw "$tmp/profile.plist" | base64 -d >"$tmp/dist.der"
check_cert "Apple Distribution certificate" "$tmp/dist.der"

if [ -n "${1:-}" ]; then
  codesign -d --extract-certificates="$tmp/cert" "$1" 2>/dev/null
  check_cert "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^Authority=//p' | head -1)" "$tmp/cert0"
fi
exit $fail
