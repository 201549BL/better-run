#!/usr/bin/env bash
# Runs the repository's checks side by side.
#
#   ./scripts/check.sh                  the everyday checks: swift, replays, rust, kotlin, worker
#   ./scripts/check.sh swift worker     only these
#   ./scripts/check.sh all              the everyday checks, then durability, ui and android
#
# ui needs a booted simulator in SIM_UDID. android needs RUNE_CHECKOUT.
# A part that can't run fails. It never counts as passed.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
everyday=(swift replays rust kotlin worker)
slow=(durability ui android)

part_swift() {
    cd "$root/ios"
    swift test --package-path Recorder --scratch-path .build/host --disable-sandbox
    ./scripts/verify-persistence.sh
}

part_replays() {
    cd "$root/ios"
    ./scripts/check-fixtures.sh
    ./scripts/verify-bluetooth-replay.sh
}

part_rust() {
    source "$root/scripts/rune-env.sh"
    cd "$root/rune-app"
    cargo fmt --check
    cargo test --locked
}

part_kotlin() {
    command -v kotlinc >/dev/null || source "$root/scripts/rune-env.sh"
    "$root/rune-app/scripts/test-kotlin.sh"
}

part_worker() {
    cd "$root/sign-in"
    [[ -d node_modules ]] || npm ci --no-audit --no-fund
    npm run check
    npm test
}

part_durability() {
    cd "$root/ios"
    python3 scripts/check-recording-durability.py --self-test
}

part_ui() {
    "$root/ios/scripts/test-ui.sh"
}

part_android() {
    source "$root/scripts/rune-env.sh"
    : "${RUNE_CHECKOUT:?Set RUNE_CHECKOUT to a checkout of the pinned Rune revision.}"
    "$root/rune-app/scripts/android.sh" "$RUNE_CHECKOUT"
}

if [[ ${1:-} == --part ]]; then
    set -e
    "part_$2"
    exit
fi

parts=()
for name in "$@"; do
    case " ${everyday[*]} ${slow[*]} all " in
        *" $name "*) ;;
        *) echo "Unknown check: $name. Choose from: ${everyday[*]} ${slow[*]} all" >&2; exit 2 ;;
    esac
    if [[ $name == all ]]; then parts+=("${everyday[@]}" "${slow[@]}"); else parts+=("$name"); fi
done
[[ ${#parts[@]} -gt 0 ]] || parts=("${everyday[@]}")

logs=$(mktemp -d "${TMPDIR:-/tmp}/better-run-check.XXXXXX")
echo "Running: ${parts[*]}"
echo "Logs: $logs"

failed=()
run_group() {
    local pids=() names=() name index
    for name in "${parts[@]}"; do
        [[ " $* " == *" $name "* ]] || continue
        "$root/scripts/check.sh" --part "$name" >"$logs/$name.log" 2>&1 &
        pids+=($!); names+=("$name")
    done
    [[ ${#pids[@]} -gt 0 ]] || return 0
    for index in "${!pids[@]}"; do
        if wait "${pids[$index]}"; then
            echo "✓ ${names[$index]}"
        else
            echo "✗ ${names[$index]}"
            tail -n 40 "$logs/${names[$index]}.log" | sed 's/^/    /'
            failed+=("${names[$index]}")
        fi
    done
}

run_group "${everyday[@]}"
# These each use most of the machine, so they wait for the others.
for name in "${slow[@]}"; do run_group "$name"; done

if [[ ${#failed[@]} -gt 0 ]]; then
    echo "Failed: ${failed[*]}"
    exit 1
fi
echo "All passed: ${parts[*]}"
