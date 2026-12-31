#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || ( $# -eq 2 && $2 != --install ) ]]; then
    echo "Usage: $0 <Rune checkout> [--install]" >&2
    exit 2
fi

rune=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."
app=$PWD
pin=$(sed -nE '/^rune[[:space:]]*=/s/.*rev[[:space:]]*=[[:space:]]*"([a-f0-9]+)".*/\1/p' Cargo.toml)
if [[ -z $pin || $(git -C "$rune" rev-parse HEAD) != "$pin" ]]; then
    echo "Check out Rune revision $pin to use the matching Android host." >&2
    exit 1
fi

sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
: "${sdk:?Set ANDROID_HOME to an Android SDK with platform and build tools 36}"
ndk=${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-$sdk/ndk/29.0.14206865}}
case $(uname -s) in
    Darwin) host=darwin-x86_64 ;;
    Linux) host=linux-x86_64 ;;
    *) echo "Android packaging requires a macOS or Linux host." >&2; exit 1 ;;
esac

target=aarch64-linux-android
build_tools=$sdk/build-tools/36.0.0
android_jar=$sdk/platforms/android-36/android.jar
ndk_bin=$ndk/toolchains/llvm/prebuilt/$host/bin
clang=$ndk_bin/${target}26-clang
if [[ ! -x $clang || ! -x $build_tools/aapt2 || ! -f $android_jar ]]; then
    echo "Install SDK platform 36, build tools 36.0.0, and Android NDK 29." >&2
    exit 1
fi
if ! command -v kotlinc >/dev/null || ! command -v keytool >/dev/null; then
    echo "Add Kotlin 2.2 and the JDK to PATH." >&2
    exit 1
fi

build_dir=${CARGO_TARGET_DIR:-$app/target}
mkdir -p "$build_dir"
build_dir=$(cd "$build_dir" && pwd)
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$clang"
export CC_aarch64_linux_android="$clang"
export AR_aarch64_linux_android="$ndk_bin/llvm-ar"
cargo build --locked --lib --target "$target" --target-dir "$build_dir"

library=$build_dir/$target/debug/libbetter_run_rune.so
python3 "$rune/scripts/check_android_so.py" --so "$library" --clang "$clang" \
    --nm "$ndk_bin/llvm-nm" --readelf "$ndk_bin/llvm-readelf" --require-symbol JNI_OnLoad

out=$build_dir/android
mkdir -p "$out"
stage=$(mktemp -d "$out/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/dex/lib/arm64-v8a"
kotlinc "$rune"/crates/rune/android/src/main/java/dev/rune/*.kt \
    "$app/android/src" \
    -cp "$android_jar" -jvm-target 11 -include-runtime -d "$stage/classes.jar"
"$build_tools/d8" --lib "$android_jar" --min-api 26 --output "$stage/dex" "$stage/classes.jar"
"$build_tools/aapt2" compile --dir "$app/android/res" -o "$stage/resources.zip"
"$build_tools/aapt2" link -I "$android_jar" --manifest "$app/android/AndroidManifest.xml" \
    -o "$stage/unaligned.apk" "$stage/resources.zip"
"$ndk_bin/llvm-strip" --strip-debug "$library" -o "$stage/dex/lib/arm64-v8a/libbetter_run_rune.so"
(cd "$stage/dex" && zip -q "$stage/unaligned.apk" classes*.dex lib/arm64-v8a/libbetter_run_rune.so)
"$build_tools/zipalign" -f -P 16 4 "$stage/unaligned.apk" "$stage/aligned.apk"

keystore=$out/debug.keystore
if [[ ! -f $keystore ]]; then
    keytool -genkeypair -noprompt -keystore "$keystore" -storepass android -keypass android \
        -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Better Run Preview"
fi
apk=$out/better-run-rune-arm64-v8a.apk
"$build_tools/apksigner" sign --ks "$keystore" --ks-pass pass:android --out "$apk" "$stage/aligned.apk"
echo "Built $apk"

if [[ ${2:-} == --install ]]; then
    "$sdk/platform-tools/adb" install -r "$apk"
    "$sdk/platform-tools/adb" shell am start -n com.betterrun.runepreview/dev.rune.BetterRunActivity
fi
