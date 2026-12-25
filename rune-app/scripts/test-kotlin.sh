#!/usr/bin/env bash
# Runs the tests for the plain Kotlin in json/, recorder/ and screens/ on this computer.
# Android's classes and org.json aren't on the classpath, so importing them there fails the build.
set -euo pipefail

cd "$(dirname "$0")/.."
if ! command -v kotlinc >/dev/null || ! command -v java >/dev/null; then
    echo "Add Kotlin 2.2 and the JDK to PATH." >&2
    exit 1
fi
kotlin_test=$(dirname "$(realpath "$(command -v kotlinc)")")/../lib/kotlin-test.jar
if [[ ! -f $kotlin_test ]]; then
    echo "This Kotlin compiler doesn't include kotlin-test.jar." >&2
    exit 1
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
plain=android/src/com/betterrun/runepreview
kotlinc "$plain/json" "$plain/recorder" "$plain/screens" android/test \
    -cp "$kotlin_test" -jvm-target 11 -include-runtime -d "$out/tests.jar"
java -cp "$out/tests.jar:$kotlin_test" com.betterrun.runepreview.RunTestsKt "$out/tests.jar"
