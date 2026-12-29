#!/bin/sh
set -eu
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG="$(xcrun --sdk iphoneos --find clang)"
exec "$CLANG" -arch arm64 -isysroot "$SDK_PATH" -mios-version-min=17.0 "$@"
