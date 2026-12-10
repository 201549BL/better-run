#!/usr/bin/env bash
set -euo pipefail

app=$(cd "$(dirname "$0")/../../rune-app" && pwd)
cd "$app"

if ! command -v cargo >/dev/null 2>&1; then
    pin=$(sed -nE '/^rune[[:space:]]*=/s/.*rev[[:space:]]*=[[:space:]]*"([a-f0-9]+)".*/\1/p' Cargo.toml)
    rune_env="$HOME/.local/share/better-run-rune/${pin:0:8}/env.sh"
    if [[ -r $rune_env ]]; then
        source "$rune_env"
    else
        export PATH="$HOME/.cargo/bin:$PATH"
    fi
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "error: The Rune build requires Cargo and the Rust toolchain in rune-app/rust-toolchain.toml." >&2
    exit 1
fi

: "${DERIVED_FILE_DIR:?Run this script as part of the BetterRun Xcode build.}"
: "${ARCHS:?Xcode must supply the architectures for the Rune library.}"
build_dir=${CARGO_TARGET_DIR:-$app/target/ios-build}
mkdir -p "$build_dir" "$DERIVED_FILE_DIR"
build_dir=$(cd "$build_dir" && pwd)

profile=debug
profile_flags=()
if [[ ${CONFIGURATION:-} == Release* ]]; then
    profile=release
    profile_flags+=(--release)
fi

libraries=()
for arch in $ARCHS; do
    case "${PLATFORM_NAME:-}:$arch" in
        iphoneos:arm64) target=aarch64-apple-ios ;;
        iphonesimulator:arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator:x86_64) target=x86_64-apple-ios ;;
        *) echo "error: Unsupported Rune target ${PLATFORM_NAME:-unknown}:$arch." >&2; exit 1 ;;
    esac
    if command -v rustup >/dev/null 2>&1 && ! rustup target list --installed | grep -qx "$target"; then
        echo "error: Run rustup target add $target in $app before building BetterRun." >&2
        exit 1
    fi
    cargo rustc --locked --lib --crate-type staticlib --target "$target" --target-dir "$build_dir" \
        ${profile_flags[@]+"${profile_flags[@]}"}
    libraries+=("$build_dir/$target/$profile/libbetter_run_rune.a")
done

output="$DERIVED_FILE_DIR/libbetter_run_rune.a"
if [[ ${#libraries[@]} == 1 ]]; then
    if ! cmp -s "${libraries[0]}" "$output"; then
        cp "${libraries[0]}" "$output"
    fi
else
    xcrun lipo -create "${libraries[@]}" -output "$output"
fi
