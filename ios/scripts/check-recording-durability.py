#!/usr/bin/env python3
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
FORMAL = ROOT / "formal/recording-durability"
SUITE = Path("Recorder/Tests/RecorderTests/SaveDurabilitySchedules.swift")
RECORDER = Path("Recorder/Sources/RecorderCore/Recorder.swift")


class CheckError(Exception):
    pass


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def execute(command, log, cwd, env=None, timeout=180):
    started = time.monotonic()
    with log.open("w") as stream:
        try:
            process = subprocess.run(command, cwd=cwd, env=env, stdout=stream,
                                     stderr=subprocess.STDOUT, timeout=timeout, check=False)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise CheckError(f"Command did not complete: {error}. See {log}") from error
    return process.returncode, log.read_text(), round(time.monotonic() - started, 3)


def toolchain():
    pins = json.loads((FORMAL / "toolchain.json").read_text())
    inventory = {}
    if shutil.which("mise"):
        listed = subprocess.run(["mise", "ls", "--installed", "--json"], capture_output=True, text=True, check=False)
        if listed.returncode == 0:
            inventory = json.loads(listed.stdout)
    jar = Path(os.environ["TLA2TOOLS"]).expanduser() if os.environ.get("TLA2TOOLS") else None
    if jar is None:
        for installations in inventory.values():
            for installation in installations:
                candidate = Path(installation["install_path"]) / "tla2tools.jar"
                if installation["version"] == pins["tlc"]["release"] and candidate.is_file():
                    jar = candidate
    if jar is None:
        cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
        jar = cache / "better-run/formal" / pins["tlc"]["release"] / "tla2tools.jar"
        if not jar.exists():
            print(f"Downloading pinned TLC {pins['tlc']['release']} to {jar}", flush=True)
            jar.parent.mkdir(parents=True, exist_ok=True)
            download = jar.with_suffix(".download")
            with urllib.request.urlopen(pins["tlc"]["url"], timeout=60) as response:
                download.write_bytes(response.read())
            if digest(download) != pins["tlc"]["sha256"]:
                download.unlink()
                raise CheckError("Downloaded TLC checksum does not match toolchain.json")
            download.replace(jar)
    if not jar.is_file() or digest(jar) != pins["tlc"]["sha256"]:
        raise CheckError(f"TLC is missing or has the wrong checksum: {jar}")

    java = os.environ.get("JAVA")
    if not java:
        for installation in inventory.get("java", []):
            if installation["version"] == pins["java"]["mise"].split("@", 1)[1]:
                java = str(Path(installation["install_path"]) / "bin/java")
    java = java or shutil.which("java")
    if not java:
        raise CheckError(f"Install {pins['java']['mise']} with mise, or set JAVA to its executable")
    java_version = subprocess.run([java, "-version"], capture_output=True, text=True, check=False)
    if java_version.returncode or pins["java"]["build"] not in java_version.stderr + java_version.stdout:
        raise CheckError(f"Java must be {pins['java']['build']}; install {pins['java']['mise']} or set JAVA")
    swift = shutil.which("swift")
    if not swift:
        raise CheckError(f"Swift {pins['swift']} is required")
    swift_version = subprocess.run([swift, "--version"], capture_output=True, text=True, check=False)
    if swift_version.returncode or f"Swift version {pins['swift']} " not in swift_version.stdout:
        raise CheckError(f"Swift {pins['swift']} is required; found {swift_version.stdout.strip()}")
    return java, jar, swift, pins


class Checks:
    def __init__(self, output, source, java, jar, swift):
        self.output, self.source = output, source
        self.java, self.jar, self.swift = java, jar, swift
        self.results = []

    def model(self, name, expected=None, replacements=None):
        folder = self.output / name
        folder.mkdir()
        shutil.copy2(FORMAL / "RecorderSave.tla", folder)
        config = (FORMAL / "RecorderSave.cfg").read_text()
        for old, new in (replacements or {}).items():
            if config.count(old) != 1:
                raise CheckError(f"Model variant {name} no longer matches its source")
            config = config.replace(old, new)
        if expected and expected != "SavedMeansDurable":
            config += f"\nINVARIANT {expected}\n"
        (folder / "RecorderSave.cfg").write_text(config)
        command = [self.java, "-XX:+UseParallelGC", "-Xmx2g", "-cp", str(self.jar),
                   "tlc2.TLC", "-workers", "1", "-seed", "1", "-fp", "0",
                   "-metadir", str(folder / "states"), "-config", "RecorderSave.cfg", "RecorderSave.tla"]
        code, text, elapsed = execute(command, folder / "tlc.log", folder)
        counts = re.search(r"([\d,]+) states generated, ([\d,]+) distinct states found, ([\d,]+) states left on queue", text)
        result = {"name": name, "seconds": elapsed, "log": str(folder / "tlc.log")}
        if counts:
            result["generated"], result["distinct"], result["remaining"] = [int(n.replace(",", "")) for n in counts.groups()]
        violation = re.search(r"Error: Invariant (\w+) is violated", text)
        if expected:
            good = code != 0 and violation and violation.group(1) == expected and "State 1:" in text
            result["status"] = "EXPECTED_COUNTEREXAMPLE" if good else "INCOMPLETE_CHECK"
        elif code == 0 and "Model checking completed. No error has been found." in text and counts and result["remaining"] == 0:
            result["status"] = "PASS"
        else:
            result["status"] = "MODEL_COUNTEREXAMPLE" if violation else "TOOL_ERROR"
        if violation:
            result["invariant"] = violation.group(1)
        self.results.append(result)
        print(f"{name}: {result['status']} ({result.get('distinct', '?')} distinct states, {elapsed}s)", flush=True)
        return result["status"] in {"PASS", "EXPECTED_COUNTEREXAMPLE"}

    def swift_check(self, name, mutation=None, test_filter="SaveDurabilitySchedules", expected_marker=None):
        folder = self.output / name
        source = folder / "source"
        source.mkdir(parents=True)
        shutil.copytree(self.source / "Recorder", source / "Recorder",
                        ignore=shutil.ignore_patterns(".build", ".swiftpm", ".DS_Store"))
        shutil.copy2(ROOT / SUITE, source / SUITE)
        if mutation:
            path = source / RECORDER
            contents = path.read_text()
            if mutation == "omit-drain":
                old = "        do { try await driver.drain(generation: generation) }\n        catch { self.error = error.localizedDescription; throw error }\n"
                if contents.count(old) != 1:
                    raise CheckError("The omit-drain mutation no longer matches Recorder.finish")
                contents = contents.replace(old, "")
            elif mutation == "publish-before-commit":
                old = "            run = candidate\n"
                anchor = "            let counts = try store.commit("
                if contents.count(old) != 1 or contents.count(anchor) != 1:
                    raise CheckError("The premature-publish mutation no longer matches Recorder.persist")
                contents = contents.replace(old, "").replace(anchor, old + anchor)
            path.write_text(contents)
        env = dict(os.environ)
        env["CLANG_MODULE_CACHE_PATH"] = str(folder / "module-cache")
        env["SWIFTPM_MODULECACHE_OVERRIDE"] = str(folder / "module-cache")
        command = [self.swift, "test", "--package-path", str(source / "Recorder"),
                   "--scratch-path", str(folder / "build"), "--disable-sandbox", "--filter", test_filter]
        code, text, elapsed = execute(command, folder / "swift.log", source, env)
        assertions = "recorded an issue" in text and "Expectation failed" in text
        passed = code == 0 and re.search(r"Test run with [1-9]\d* tests? .* passed", text)
        if expected_marker:
            status = "EXPECTED_COUNTEREXAMPLE" if code != 0 and assertions and expected_marker in text and "Build complete!" in text else "INCOMPLETE_CHECK"
        elif passed:
            status = "PASS"
        else:
            status = "SWIFT_COUNTEREXAMPLE" if assertions else "TOOL_ERROR"
        cases = re.search(r"with (\d+) test cases passed", text)
        result = {"name": name, "status": status, "seconds": elapsed, "log": str(folder / "swift.log")}
        if cases:
            result["generatedSchedules"] = int(cases.group(1))
        self.results.append(result)
        print(f"{name}: {status} ({elapsed}s; {folder / 'swift.log'})", flush=True)
        return status in {"PASS", "EXPECTED_COUNTEREXAMPLE"}


def main():
    parser = argparse.ArgumentParser(description="Check bounded Save durability and controlled actual-Swift schedules.")
    parser.add_argument("--source-root", type=Path, default=ROOT, help="Product source tree to compile; the check's canonical tests are copied into a fresh scratch tree.")
    parser.add_argument("--self-test", action="store_true", help="Also check model and actual-source mutants, then compile and check unchanged source again.")
    parser.add_argument("--output", type=Path, help="New directory for private logs, source copies, and builds; defaults to ignored .audit.")
    args = parser.parse_args()
    source = args.source_root.resolve()
    if not (source / "Recorder/Package.swift").is_file():
        parser.error("--source-root must contain Recorder/Package.swift")
    output = (args.output or ROOT / ".audit/recording-durability" / f"{time.strftime('%Y%m%d-%H%M%S')}-{os.getpid()}").resolve()
    try:
        output.mkdir(parents=True, exist_ok=False)
    except OSError as error:
        parser.error(f"--output must be a new writable directory: {error}")
    print(f"Logs and scratch builds: {output}", flush=True)
    drift = []
    summary = {"sourceRoot": str(source)}
    checks = None
    try:
        coverage = json.loads((FORMAL / "coverage.json").read_text())
        drift = [entry["path"] for entry in coverage["sources"]
                 if not (source / entry["path"]).is_file() or digest(source / entry["path"]) != entry["sha256"]]
        summary.update(syncCommit=coverage["syncCommit"], mappingDrift=drift)
        java, jar, swift, pins = toolchain()
        summary["toolchain"] = pins
        checks = Checks(output, source, java, jar, swift)
        checks.model("model-baseline")
        checks.model("reach-nonempty-save", expected="NoNonemptySave")
        checks.model("reach-retried-save", expected="NoRetriedNonemptySave")
        if args.self_test:
            checks.model("model-omit-drain", expected="SavedMeansDurable", replacements={"SkipDrain = FALSE": "SkipDrain = TRUE"})
            checks.model("model-premature-publish", expected="SavedMeansDurable", replacements={"PublishBeforeCommit = FALSE": "PublishBeforeCommit = TRUE"})
            # Each variant has its own source copy, build and caches, so they can run side by side.
            with ThreadPoolExecutor() as pool:
                variants = [
                    pool.submit(checks.swift_check, "swift-baseline"),
                    pool.submit(checks.swift_check, "swift-omit-drain", mutation="omit-drain",
                                test_filter="SaveDurabilitySchedules/queuedEvidenceBeforeFinish", expected_marker="SAVE_DURABILITY_EVIDENCE"),
                    pool.submit(checks.swift_check, "swift-premature-publish", mutation="publish-before-commit",
                                test_filter="SaveDurabilitySchedules/savedStateRequiresCommit", expected_marker="SAVE_DURABILITY_STATE"),
                ]
            for variant in variants:
                variant.result()
            checks.swift_check("swift-restored")
        else:
            checks.swift_check("swift-baseline")
        statuses = {result["status"] for result in checks.results}
        if statuses & {"MODEL_COUNTEREXAMPLE", "SWIFT_COUNTEREXAMPLE"}:
            summary["status"], code = "COUNTEREXAMPLE", 1
        elif statuses & {"TOOL_ERROR", "INCOMPLETE_CHECK"}:
            summary["status"], code = "INCOMPLETE_CHECK", 2
        elif drift:
            summary["status"], code = "MODEL_MAPPING_REVIEW_REQUIRED", 3
        else:
            summary["status"], code = "PASS", 0
    except (CheckError, OSError, ValueError) as error:
        summary["status"], summary["error"], code = "TOOL_ERROR", str(error), 2
        print(f"TOOL_ERROR: {error}", file=sys.stderr)
    if checks:
        summary["checks"] = checks.results
    (output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    if drift:
        print("MODEL_MAPPING_REVIEW_REQUIRED: " + ", ".join(drift), flush=True)
    print(f"{summary['status']}: {output / 'summary.json'}", flush=True)
    print("Read every TLA+ result with pstack /statechart. A pass covers the stated model bounds and controlled Swift cases.")
    return code


if __name__ == "__main__":
    sys.exit(main())
