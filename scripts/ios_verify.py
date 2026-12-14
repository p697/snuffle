"""Build once, then run disjoint test selections on idle iOS simulators."""
import argparse
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess as sp
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
OUT = IOS / "build/verification"
DD = OUT / "DerivedData"
LOCKFILE = IOS / "Snuffle.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
SMOKE = ["testWelcomeOffersDemoAndConnect", "testRefreshCountsAndShowsCards", "testAskWaitsForConsent"]
PHOTO = "testAskSelectRemoveAndSendPhotoWithoutText"
UNIT = "SnuffleTests"
STORE = "SnuffleTests/ProStoreTests"
PROJECT = ["-project", "Snuffle.xcodeproj", "-scheme", "Snuffle", "-derivedDataPath", str(DD)]
LIMITS = ["-parallel-testing-enabled", "NO", "-test-timeouts-enabled", "YES",
          "-maximum-test-execution-time-allowance", "180", "-collect-test-diagnostics", "never"]


def output(*cmd):
    return sp.check_output(cmd, text=True).strip()


def bounded(cmd, seconds, **kwargs):
    """Run `cmd` with a hard limit, since macOS has no `timeout`: past `seconds` its whole process group gets
    SIGTERM, then SIGKILL 30 s later, and the result exits 124 like `timeout -k 30`. Like `timeout`, a command
    that ends in time leaves its background processes alone (simulators and build services outlive it)."""
    process = sp.Popen(cmd, start_new_session=True, **kwargs)
    try:
        return sp.CompletedProcess(cmd, process.wait(seconds))
    except sp.TimeoutExpired:
        print(f"Stopped {cmd[0]} after {seconds} s", flush=True)
        stop(process, signal.SIGTERM)
        try:
            process.wait(30)
        except sp.TimeoutExpired:
            pass
        stop(process, signal.SIGKILL)
        process.wait()
        return sp.CompletedProcess(cmd, 124)
    except BaseException:
        stop(process, signal.SIGKILL)
        process.wait()
        raise


def stop(process, sig):
    try:
        os.killpg(process.pid, sig)
    except ProcessLookupError:
        pass


def run(*cmd, seconds=180):
    result = bounded(cmd, seconds)
    if result.returncode:
        raise sp.CalledProcessError(result.returncode, cmd)


def choose_devices(runtimes, wanted, parallel):
    phones = []
    for runtime, devices in runtimes.items():
        version = re.search(r"\.iOS-(27(?:-\d+)*)(?:-|$)", runtime)
        if not version:
            continue
        for d in devices:
            model = d["deviceTypeIdentifier"].split(".")[-1]
            if model.startswith("iPhone") and (d["state"] == "Shutdown" or d["udid"] == wanted):
                phones.append(dict(d, runtime=runtime, version=tuple(map(int, version[1].split("-")))))
    if wanted:
        phones = [d for d in phones if d["udid"] == wanted]
    else:
        # Leave named QA pools and foldable posture selection to their owners.
        phones = [d for d in phones if d["name"].startswith("iPhone") and "Duo" not in d["deviceTypeIdentifier"]]
    phones.sort(key=lambda d: (d["version"], "Pro" in d["name"]), reverse=True)
    if not phones:
        raise SystemExit("No matching iOS 27 simulator. Set SNUFFLE_SIMULATOR to an available iPhone UUID.")
    return [d for d in phones if d["runtime"] == phones[0]["runtime"]][:2 if parallel else 1]


def balance(cases, count, durations, units=True):
    # The primary simulator also runs the app unit tests. Keep Photos on the seeded device.
    lanes = [[] for _ in range(count)]
    costs = [55 if units else 0] + [0] * (count - 1)

    def weight(name):
        return durations.get(name, 75 if name == PHOTO else 30)

    for name in sorted(cases, key=lambda n: (n != PHOTO, -weight(n))):
        i = 0 if name == PHOTO else costs.index(min(costs))
        lanes[i].append(name)
        costs[i] += weight(name)
    return lanes


def source_inputs():
    # Local overrides, a dirty tree or a custom test environment must never produce reusable evidence.
    if (any((IOS / "Config" / name).exists() for name in ("Local.xcconfig", "Secrets.xcconfig"))
            or any(k.startswith("TEST_RUNNER_") for k in os.environ)
            or os.getenv("XCODE_XCCONFIG_FILE") or output("git", "status", "--porcelain", "--", ".", "../scripts")):
        return None
    return dict(ios=output("git", "rev-parse", "HEAD:ios"), scripts=output("git", "rev-parse", "HEAD:scripts"),
                xcode=output("xcodebuild", "-version"), generator=output("xcodegen", "--version"))


def inputs(source):
    if source:
        return dict(source, dependencies=hashlib.sha256(LOCKFILE.read_bytes()).hexdigest())
    return None


def device_key(device):
    return [device["runtime"], device["deviceTypeIdentifier"], device["udid"]]


def previous(directory):
    directory.mkdir(parents=True, exist_ok=True)
    files = sorted(directory.glob("quick-*.json"), reverse=True)
    for path in files[24:]:
        path.unlink(missing_ok=True)
    for path in files[:24]:
        try:
            data = json.loads(path.read_text())
            if (0 <= time.time() - data["time"] < 86400 and isinstance(data.get("durations"), dict)
                    and isinstance(data.get("lanes"), list) and isinstance(data.get("passed"), bool)):
                yield data
        except (ValueError, KeyError, TypeError, FileNotFoundError):
            continue


def covered(history, fingerprint, device):
    if not fingerprint or "Duo" in device["deviceTypeIdentifier"]:
        return set()
    passed = set()
    for report in history:
        if report.get("inputs") != fingerprint:
            continue
        if not report.get("passed"):
            break  # A later failed run invalidates earlier evidence.
        for lane in report["lanes"]:
            if lane["device"] == device_key(device):
                passed.update(lane["executed"])
    return passed


def plan(cases, devices, history, fingerprint, purchases):
    hits = [covered(history, fingerprint, d) for d in devices]
    required = {UNIT, STORE} if purchases else {UNIT}
    units = not required.issubset(hits[0])
    lanes = [dict(device=device_key(d), reused=[], executed=[]) for d in devices]
    lanes[0]["executed" if units else "reused"] = sorted(required)
    remaining = []
    for case in cases:
        for i, passed in enumerate(hits):
            if case in passed:
                lanes[i]["reused"].append(case)
                break
        else:
            remaining.append(case)
    durations = {}
    for report in reversed(history):
        durations.update(report.get("durations", {}))
    for lane, names in zip(lanes, balance(remaining, len(devices), durations, units)):
        lane["executed"].extend(names)
    return lanes


def can_split():
    # Check after compilation. Other tasks may have started while Xcode was building.
    pressure = sp.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], capture_output=True, text=True)
    if pressure.stdout.strip() != "1" or sp.run(["pgrep", "-x", "xcodebuild"], capture_output=True).returncode != 1:
        return False
    # Six active simulators caused paging and timing failures on the release machine.
    booted = json.loads(output("xcrun", "simctl", "list", "devices", "booted", "-j"))["devices"]
    return sum(map(len, booted.values())) < 4


def limit_concurrency(lanes):
    if len(lanes) == 2 and all(lane["executed"] for lane in lanes) and not can_split():
        print("Busy host. Running pending checks on one simulator.")
        lanes[0]["executed"].extend(lanes[1]["executed"])
        lanes[1]["executed"].clear()


def test_results(path, expected):
    data = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(path)))

    def walk(nodes):
        for node in nodes:
            yield node
            yield from walk(node.get("children", []))

    bundles = {node["nodeType"]: node for node in walk(data["testNodes"])
               if node["nodeType"].endswith("test bundle") and node.get("result") == "Passed"}
    if STORE in expected and UNIT not in expected:
        raise RuntimeError("Purchase coverage requires the app suite")
    if UNIT in expected:
        unit = bundles.get("Unit test bundle", {})
        nodes = list(walk(unit.get("children", [])))
        if unit.get("name") != UNIT or not nodes or any(n.get("result") == "Skipped" for n in nodes):
            raise RuntimeError("Missing or skipped app unit tests")
        if STORE in expected and not any(n["name"] == "ProStoreTests" and n.get("result") == "Passed" for n in nodes):
            raise RuntimeError("Missing purchase tests")
    ui = bundles.get("UI test bundle", {})
    cases = {n["name"].removesuffix("()"): n["durationInSeconds"]
             for n in walk(ui.get("children", [])) if n["nodeType"] == "Test Case" and n.get("result") == "Passed"}
    missing = set(expected) - {UNIT, STORE} - cases.keys()
    if missing:
        raise RuntimeError(f"Tests missing or skipped: {sorted(missing)}")
    return cases


def seed(device):
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        for folder in ("en", "zh-hans"):
            for path in (ROOT / "site/public/media" / folder).glob("*.webp"):
                run("sips", "-s", "format", "png", str(path), "--out", f"{tmp}/{folder}-{path.stem}.png")
        run("xcrun", "simctl", "addmedia", device, *map(str, Path(tmp).glob("*.png")))


def execute(device, lane, path, full):
    tests = lane["executed"]
    if not tests:
        return {}
    udid = device["udid"]
    started = time.monotonic()
    try:
        # Boots a shut-down simulator and waits until it is ready, which a separate `boot` does not.
        run("xcrun", "simctl", "bootstatus", udid, "-b", seconds=600)
        if os.getenv("SNUFFLE_SEED_PHOTOS") == "1" and (full or PHOTO in tests):
            seed(udid)
        args = []
        if UNIT in tests:
            args.append("-only-testing:SnuffleTests")
            if STORE not in tests:
                args.append("-skip-testing:SnuffleTests/ProStoreTests")
        if full:
            args.append("-only-testing:SnuffleUITests")
        else:
            args.extend(f"-only-testing:SnuffleUITests/SnuffleUITests/{name}" for name in tests if name not in (UNIT, STORE))
        print(f'{device["name"]}: {tests} -> {path}')
        run("xcodebuild", "test-without-building", *PROJECT, "-destination", f"id={udid}",
            "-resultBundlePath", str(path), *LIMITS, *args, seconds=5400 if full else 1800)
        return {} if full else test_results(path, tests)
    finally:
        if device["state"] == "Shutdown":
            sp.run(["xcrun", "simctl", "shutdown", udid], check=False, timeout=60)
        lane["seconds"] = round(time.monotonic() - started, 1)


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("quick", "full"))
    parser.add_argument("--purchases", action="store_true")
    parser.add_argument("--reuse", action="store_true", help="Reuse matching successful local quick checks")
    parser.add_argument("--serial", action="store_true")
    parser.add_argument("cases", nargs="*")
    args = parser.parse_intermixed_args(argv)
    full = args.mode == "full"
    if full and (args.cases or args.reuse):
        parser.error("Full verification runs all UI cases without reuse")
    os.chdir(IOS)
    started = time.monotonic()
    cases = list(dict.fromkeys(SMOKE + args.cases))
    available = re.findall(r"^    func (test\w+)\(", Path("SnuffleUITests/SnuffleUITests.swift").read_text(), re.M)
    if set(cases) - set(available):
        parser.error(f"Unknown tests: {set(cases) - set(available)}")
    devices = choose_devices(json.loads(output("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"],
                             os.getenv("SNUFFLE_SIMULATOR"), not (args.serial or full or args.purchases) and len(cases) >= 6)
    cache = Path(output("git", "rev-parse", "--git-common-dir")) / "snuffle-quick"
    history = [] if full else list(previous(cache))
    OUT.mkdir(parents=True, exist_ok=True)
    stamp = f"{args.mode}-{time.time_ns()}"
    commit = output("git", "rev-parse", "HEAD")
    print(f"Verifying {commit} ({args.mode})")
    source = None if full else source_inputs()
    run("xcodegen", "generate", "--quiet")
    run("xcodebuild", "build-for-testing", *PROJECT, "-destination", "id=" + devices[0]["udid"],
        "COMPILER_INDEX_STORE_ENABLE=NO", seconds=1800)
    fingerprint = inputs(source)
    report = dict(commit=commit, inputs=fingerprint, time=time.time(), passed=False, lanes=[], durations={},
                  buildSeconds=round(time.monotonic() - started, 1))
    report["lanes"] = plan([] if full else cases, devices, history, fingerprint if args.reuse else None, args.purchases)
    limit_concurrency(report["lanes"])
    for lane in report["lanes"]:
        if lane["reused"]:
            print("Reused:", lane["reused"])
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(devices)) as pool:
            tasks = [pool.submit(execute, device, lane, OUT / f"{stamp}-{i}.xcresult", full)
                     for i, (device, lane) in enumerate(zip(devices, report["lanes"]))]
            for task in tasks:
                report["durations"].update(task.result())
        run("python3", "scripts/localization.py", "check", "--derived-data", str(DD))
        if fingerprint and (inputs(source_inputs()) != fingerprint or output("git", "rev-parse", "HEAD") != commit):
            raise RuntimeError("Verification inputs changed while tests ran")
        report["passed"] = True
    finally:
        report["seconds"] = round(time.monotonic() - started, 1)
        result = OUT / f"{stamp}.json"
        result.write_text(json.dumps(report, indent=2) + "\n")
        if fingerprint and (not report["passed"] or any(l["executed"] for l in report["lanes"])):
            tmp = cache / f"{stamp}.tmp"
            tmp.write_bytes(result.read_bytes())
            tmp.replace(cache / result.name)
        print(f"Verification report: {result} ({report['seconds']}s)")
    print(f"Verified {commit} ({args.mode})")
    return report


if __name__ == "__main__":
    main()
