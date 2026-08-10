#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OPENSSL_APPLE_TAG=v1.1.1w
OPENSSL_APPLE_COMMIT=c1fca6db99a3cc2c01abb6e3c134d819373451a7
OPENSSL_VERSION=1.1.1w
OPENSSL_ARCHIVE_SHA256=cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8
MIN_IOS_VERSION=14.0

OUTPUT="${OUTPUT:-$REPO_ROOT/.build/openssl_cli.xcframework}"
OPENSSL_XCFRAMEWORK="${OPENSSL_XCFRAMEWORK:-$REPO_ROOT/xcfs/.build/artifacts/xcfs/openssl/openssl.xcframework}"
if [ -d "$REPO_ROOT/.build/ios_system/ios_system.xcframework" ]; then
    default_ios_system="$REPO_ROOT/.build/ios_system/ios_system.xcframework"
else
    default_ios_system="$REPO_ROOT/.build/artifacts/ios_system/ios_system/ios_system.xcframework"
fi
IOS_SYSTEM_XCFRAMEWORK="${IOS_SYSTEM_XCFRAMEWORK:-$default_ios_system}"
WORK_ROOT="${OPENSSL_CLI_WORK_ROOT:-$REPO_ROOT/.build/openssl_cli-build}"

require_directory() {
    if [ ! -d "$1" ]; then
        echo "Required directory is missing: $1" >&2
        exit 1
    fi
}

require_directory "$OPENSSL_XCFRAMEWORK"
require_directory "$IOS_SYSTEM_XCFRAMEWORK"

rm -rf "$WORK_ROOT"
mkdir -p "$WORK_ROOT"
git clone --quiet --depth 1 --branch "$OPENSSL_APPLE_TAG" https://github.com/holzschu/openssl-apple.git "$WORK_ROOT/openssl-apple"

actual_commit="$(git -C "$WORK_ROOT/openssl-apple" rev-parse HEAD)"
if [ "$actual_commit" != "$OPENSSL_APPLE_COMMIT" ]; then
    echo "openssl-apple commit mismatch: expected $OPENSSL_APPLE_COMMIT, got $actual_commit" >&2
    exit 1
fi

patch --quiet -p1 -d "$WORK_ROOT/openssl-apple" < "$SCRIPT_DIR/openssl_cli/preserve-openssl-source.patch"

archive="$WORK_ROOT/openssl-apple/openssl-$OPENSSL_VERSION.tar.gz"
if [ -n "${OPENSSL_SOURCE_ARCHIVE:-}" ]; then
    cp "$OPENSSL_SOURCE_ARCHIVE" "$archive"
else
    /usr/bin/curl \
        --fail \
        --location \
        --retry 5 \
        --retry-delay 2 \
        --output "$archive" \
        "https://www.openssl.org/source/old/1.1.1/openssl-$OPENSSL_VERSION.tar.gz"
fi

actual_archive_sha="$(/usr/bin/shasum -a 256 "$archive" | awk '{print $1}')"
if [ "$actual_archive_sha" != "$OPENSSL_ARCHIVE_SHA256" ]; then
    echo "OpenSSL archive SHA-256 mismatch: expected $OPENSSL_ARCHIVE_SHA256, got $actual_archive_sha" >&2
    exit 1
fi

(
    cd "$WORK_ROOT/openssl-apple"
    ./build-libssl.sh \
        --cleanup \
        --disable-bitcode \
        --min-ios-sdk="$MIN_IOS_VERSION" \
        --targets="ios-sim-cross-arm64 ios64-cross-arm64" \
        --version="$OPENSSL_VERSION"
)

build_slice() {
    local source_dir="$1"
    local sdk="$2"
    local platform_flag="$3"
    local openssl_slice="$4"
    local ios_system_slice="$5"
    local platform_name="$6"
    local framework_dir="$WORK_ROOT/frameworks/$platform_name/openssl_cli.framework"
    local sdk_path cross_top cross_sdk
    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    cross_top="$(dirname "$(dirname "$sdk_path")")"
    cross_sdk="$(basename "$sdk_path")"

    patch --quiet -p1 -d "$source_dir" < "$SCRIPT_DIR/openssl_cli/openssl-apps-ios-system.patch"
    local app_objects=()
    while IFS= read -r object; do
        app_objects+=("apps/$(basename "$object")")
    done < <(find "$source_dir/apps" -maxdepth 1 -name '*.o' -print | sort)
    make -C "$source_dir" \
        -j "$(sysctl -n hw.ncpu)" \
        CROSS_TOP="$cross_top" \
        CROSS_SDK="$cross_sdk" \
        IOS_MIN_SDK_VERSION="$MIN_IOS_VERSION" \
        "${app_objects[@]}"

    mkdir -p "$framework_dir"
    cp "$SCRIPT_DIR/openssl_cli/Info.plist" "$framework_dir/Info.plist"
    cp "$SCRIPT_DIR/openssl_cli/openssl.cnf" "$framework_dir/openssl.cnf"
    /usr/libexec/PlistBuddy -c "Add :CFBundleSupportedPlatforms array" "$framework_dir/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :CFBundleSupportedPlatforms:0 string $platform_name" "$framework_dir/Info.plist"

    xcrun --sdk "$sdk" clang \
        -dynamiclib \
        -arch arm64 \
        "$platform_flag" \
        -Wl,-install_name,@rpath/openssl_cli.framework/openssl_cli \
        -o "$framework_dir/openssl_cli" \
        "$source_dir"/apps/*.o \
        -F "$OPENSSL_XCFRAMEWORK/$openssl_slice" \
        -F "$IOS_SYSTEM_XCFRAMEWORK/$ios_system_slice" \
        -framework openssl \
        -framework ios_system

    nm -gj "$framework_dir/openssl_cli" | grep -qx _main
    if nm -u "$framework_dir/openssl_cli" | grep -Eq '_(fork|waitpid|setpgid)$'; then
        echo "$platform_name slice retains unsupported process symbols" >&2
        exit 1
    fi
}

build_slice \
    "$WORK_ROOT/openssl-apple/src/iPhoneOS-arm64/openssl-$OPENSSL_VERSION" \
    iphoneos \
    -miphoneos-version-min="$MIN_IOS_VERSION" \
    ios-arm64 \
    ios-arm64 \
    iPhoneOS

build_slice \
    "$WORK_ROOT/openssl-apple/src/iPhoneSimulator-arm64/openssl-$OPENSSL_VERSION" \
    iphonesimulator \
    -mios-simulator-version-min="$MIN_IOS_VERSION" \
    ios-arm64_x86_64-simulator \
    ios-arm64_x86_64-simulator \
    iPhoneSimulator

rm -rf "$OUTPUT"
xcodebuild -create-xcframework \
    -framework "$WORK_ROOT/frameworks/iPhoneOS/openssl_cli.framework" \
    -framework "$WORK_ROOT/frameworks/iPhoneSimulator/openssl_cli.framework" \
    -output "$OUTPUT"

echo "Created $OUTPUT"
