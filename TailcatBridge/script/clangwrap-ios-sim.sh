#!/bin/sh
set -eu
SDK_PATH="$(xcrun --sdk iphonesimulator --show-sdk-path)"
CLANG="$(xcrun --sdk iphonesimulator --find clang)"
exec "$CLANG" -arch arm64 -isysroot "$SDK_PATH" -mios-simulator-version-min=17.0 "$@"
