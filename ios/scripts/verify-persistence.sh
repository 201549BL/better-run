#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
trial_directory=$(mktemp -d "${TMPDIR:-/tmp}/better-run-probe.XXXXXX")
trap 'rm -rf "$trial_directory"' EXIT
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$trial_directory/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift build --package-path Recorder --scratch-path .build/host --disable-sandbox
binary_directory=$(swift build --package-path Recorder --scratch-path .build/host --disable-sandbox --show-bin-path)
"$binary_directory/recorder-probe" start "$trial_directory/trial.sqlite" > "$trial_directory/start.json"
"$binary_directory/recorder-probe" inspect "$trial_directory/trial.sqlite" > "$trial_directory/reopen.json"
"$binary_directory/recorder-probe" save "$trial_directory/trial.sqlite" > "$trial_directory/save.json"
python3 - "$trial_directory" <<'PY'
import json
import pathlib
import sys
path = pathlib.Path(sys.argv[1])
rows = [json.loads((path / f'{name}.json').read_text()) for name in ('start', 'reopen', 'save')]
assert [r['run']['state'] for r in rows] == ['recording', 'interrupted', 'saved']
assert len({r['run']['id']['value'] for r in rows}) == 1
assert rows[1]['run']['endedAt'] == rows[0]['run']['checkpoint']['utc']
assert rows[2]['run']['endedAt'] == rows[1]['run']['endedAt']
assert rows[2]['run']['activeSeconds'] == rows[0]['run']['activeSeconds']
print('PASS: separate start, reopen, and save processes preserve identity, active time, and cutoff.')
PY
