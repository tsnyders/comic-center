#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "::error::Usage: $0 <tag> <pubspec_path> [latest_tag]"
  exit 1
fi

TAG="$1"
PUBSPEC="$2"
LATEST_TAG="${3:-}"

if [ ! -f "$PUBSPEC" ]; then
  echo "::error::pubspec file not found: $PUBSPEC"
  exit 1
fi

VERSION_LINE=$(grep -E '^version:[[:space:]]*' "$PUBSPEC" | head -1 | sed -E 's/^version:[[:space:]]*//; s/[[:space:]]+$//')
if [[ ! "$VERSION_LINE" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)$ ]]; then
  echo "::error::Invalid pubspec version '$VERSION_LINE' (expected X.Y.Z+CODE)"
  exit 1
fi

PUBSPEC_VERSION="${BASH_REMATCH[1]}"
PUBSPEC_CODE="${BASH_REMATCH[2]}"
EXPECTED_TAG="v${PUBSPEC_VERSION}-build.${PUBSPEC_CODE}"

if [ "$TAG" != "$EXPECTED_TAG" ]; then
  echo "::error::Tag '$TAG' does not match pubspec version '$EXPECTED_TAG'"
  exit 1
fi

LATEST_CODE=0
if [ -n "$LATEST_TAG" ]; then
  if [[ "$LATEST_TAG" =~ \.([0-9]+)$ ]]; then
    LATEST_CODE="${BASH_REMATCH[1]}"
  fi
fi

if [ "$PUBSPEC_CODE" -le "$LATEST_CODE" ]; then
  echo "::error::versionCode ($PUBSPEC_CODE) must be strictly greater than latest release build ($LATEST_CODE from '$LATEST_TAG')"
  exit 1
fi

echo "Verified tag=$TAG version=$PUBSPEC_VERSION code=$PUBSPEC_CODE (latest_code=$LATEST_CODE)"
