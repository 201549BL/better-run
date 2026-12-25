# Puts Cargo on PATH for the Rune build. Source this file. It expects Rune's pin in rune-app/Cargo.toml.
if ! command -v cargo >/dev/null 2>&1; then
    rune_app=$(cd "$(dirname "${BASH_SOURCE[0]}")/../rune-app" && pwd)
    rune_pin=$(sed -nE '/^rune[[:space:]]*=/s/.*rev[[:space:]]*=[[:space:]]*"([a-f0-9]+)".*/\1/p' "$rune_app/Cargo.toml")
    rune_env="$HOME/.local/share/better-run-rune/${rune_pin:0:8}/env.sh"
    if [[ -r $rune_env ]]; then
        source "$rune_env"
    else
        export PATH="$HOME/.cargo/bin:$PATH"
    fi
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "error: This needs Cargo and the Rust toolchain in rune-app/rust-toolchain.toml." >&2
    return 1
fi
