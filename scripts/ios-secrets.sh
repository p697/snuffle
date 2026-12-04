#!/usr/bin/env bash
# Writes ios/Config/Secrets.xcconfig (git-ignored) from the login Keychain, for builds that ship the secrets the app
# needs: GitHub's client secret (see GitHubAuth). Builds without it work, but cannot sign in to GitHub.
#   scripts/ios-secrets.sh [ios dir]        defaults to this checkout's ios/
# Store the secret once; the prompt does not echo it:
#   security add-generic-password -U -a snuffle -s snuffle-github-client-secret -w     (then paste at the prompt)
set -euo pipefail

ios=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../ios" && pwd)}
if ! secret=$(security find-generic-password -a snuffle -s snuffle-github-client-secret -w 2>/dev/null); then
  echo "No snuffle-github-client-secret in the Keychain: see scripts/ios-secrets.sh." >&2
  exit 1
fi
umask 077
printf 'SNUFFLE_GITHUB_CLIENT_SECRET = %s\n' "$secret" >"$ios/Config/Secrets.xcconfig"
