#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DASH_TAG=v0.5.11.5
DASH_COMMIT=663e4c875840363356b2ed05e5539b1422c25e6b
MIN_IOS_VERSION=14.0

OUTPUT_ROOT="${OUTPUT_ROOT:-$REPO_ROOT/.build}"
if [ -d "$REPO_ROOT/.build/ios_system/ios_system.xcframework" ]; then
    default_ios_system="$REPO_ROOT/.build/ios_system/ios_system.xcframework"
else
    default_ios_system="$REPO_ROOT/.build/artifacts/ios_system/ios_system/ios_system.xcframework"
fi
IOS_SYSTEM_XCFRAMEWORK="${IOS_SYSTEM_XCFRAMEWORK:-$default_ios_system}"
WORK_ROOT="${DASH_WORK_ROOT:-$REPO_ROOT/.build/dash-build}"
FRAMEWORK_NAMES=(dash dashA dashB dashC dashD dashE)

if [ ! -d "$IOS_SYSTEM_XCFRAMEWORK" ]; then
    echo "Required ios_system XCFramework is missing: $IOS_SYSTEM_XCFRAMEWORK" >&2
    exit 1
fi

rm -rf "$WORK_ROOT"
mkdir -p "$WORK_ROOT"
git clone --quiet --depth 1 --branch "$DASH_TAG" \
    https://github.com/herbertx/dash.git "$WORK_ROOT/source"

actual_commit="$(git -C "$WORK_ROOT/source" rev-parse HEAD)"
if [ "$actual_commit" != "$DASH_COMMIT" ]; then
    echo "dash commit mismatch: expected $DASH_COMMIT, got $actual_commit" >&2
    exit 1
fi

patch --quiet -p1 -d "$WORK_ROOT/source" \
    < "$SCRIPT_DIR/dash/dash-ios-system.patch"

(
    cd "$WORK_ROOT/source"
    ./autogen.sh
    CC_FOR_BUILD="clang -std=gnu89" ./configure --without-libedit
    make -C src CC_FOR_BUILD="clang -std=gnu89" \
        builtins.c init.c nodes.c signames.c syntax.c
)

sources=(
    alias.c arith_yacc.c arith_yylex.c cd.c error.c eval.c exec.c
    expand.c histedit.c input.c jobs.c mail.c main.c memalloc.c
    miscbltin.c mystring.c options.c parser.c redir.c show.c trap.c
    output.c bltin/printf.c system.c bltin/test.c bltin/times.c var.c
    builtins.c init.c nodes.c signames.c syntax.c
)

build_slice() {
    local sdk="$1"
    local platform_flag="$2"
    local ios_system_slice="$3"
    local platform_name="$4"
    local object_dir="$WORK_ROOT/objects/$platform_name"
    local source object_name framework_name framework_dir

    mkdir -p "$object_dir"
    for source in "${sources[@]}"; do
        object_name="${source//\//_}"
        object_name="${object_name%.c}.o"
        xcrun --sdk "$sdk" clang \
            -arch arm64 \
            "$platform_flag" \
            -fPIC \
            -O2 \
            -Wall \
            -DBSD=1 \
            -DSHELL \
            -Dstat64=stat \
            -Dfstat64=fstat \
            -Dlstat64=lstat \
            -Dopen64=open \
            -Dreaddir64=readdir \
            -Ddirent64=dirent \
            -I "$WORK_ROOT/source" \
            -I "$WORK_ROOT/source/src" \
            -I "$WORK_ROOT/source/src/bltin" \
            -include "$WORK_ROOT/source/config.h" \
            -include "$SCRIPT_DIR/dash/ios_system_prefix.h" \
            -c "$WORK_ROOT/source/src/$source" \
            -o "$object_dir/$object_name"
    done

    for framework_name in "${FRAMEWORK_NAMES[@]}"; do
        framework_dir="$WORK_ROOT/frameworks/$platform_name/$framework_name.framework"
        mkdir -p "$framework_dir"
        cp "$SCRIPT_DIR/dash/Info.plist" "$framework_dir/Info.plist"
        /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $framework_name" "$framework_dir/Info.plist"
        /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier org.ios-system.$framework_name" "$framework_dir/Info.plist"
        /usr/libexec/PlistBuddy -c "Set :CFBundleName $framework_name" "$framework_dir/Info.plist"
        /usr/libexec/PlistBuddy \
            -c "Add :CFBundleSupportedPlatforms array" \
            "$framework_dir/Info.plist"
        /usr/libexec/PlistBuddy \
            -c "Add :CFBundleSupportedPlatforms:0 string $platform_name" \
            "$framework_dir/Info.plist"

        xcrun --sdk "$sdk" clang \
            -dynamiclib \
            -arch arm64 \
            "$platform_flag" \
            -Wl,-install_name,@rpath/$framework_name.framework/$framework_name \
            -o "$framework_dir/$framework_name" \
            "$object_dir"/*.o \
            -F "$IOS_SYSTEM_XCFRAMEWORK/$ios_system_slice" \
            -framework ios_system

        nm -gj "$framework_dir/$framework_name" | grep -qx _main
        if nm -u "$framework_dir/$framework_name" | grep -q ' _vfork$'; then
            echo "$platform_name $framework_name slice retains an unsupported vfork reference" >&2
            exit 1
        fi
        otool -D "$framework_dir/$framework_name" | grep -q \
            "@rpath/$framework_name.framework/$framework_name"
        otool -L "$framework_dir/$framework_name" | grep -q \
            '@rpath/ios_system.framework/ios_system'
    done
}

build_slice \
    iphoneos \
    -miphoneos-version-min="$MIN_IOS_VERSION" \
    ios-arm64 \
    iPhoneOS

build_slice \
    iphonesimulator \
    -mios-simulator-version-min="$MIN_IOS_VERSION" \
    ios-arm64_x86_64-simulator \
    iPhoneSimulator

for framework_name in "${FRAMEWORK_NAMES[@]}"; do
    output="$OUTPUT_ROOT/$framework_name.xcframework"
    rm -rf "$output"
    xcodebuild -create-xcframework \
        -framework "$WORK_ROOT/frameworks/iPhoneOS/$framework_name.framework" \
        -framework "$WORK_ROOT/frameworks/iPhoneSimulator/$framework_name.framework" \
        -output "$output"
    echo "Created $output"
done
