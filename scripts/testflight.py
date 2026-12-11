"""Internal TestFlight delivery from a clean worktree pinned at request time."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess as sp
import time

import ios_verify
from ios_verify import IOS, ROOT, output, run
import testflight_status


def check_source(commit):
    if not re.fullmatch("[a-f0-9]{40}", commit) or output("git", "rev-parse", "HEAD") != commit:
        raise SystemExit("Check out the full request-time SHA in a dedicated release worktree.")
    if output("git", "status", "--porcelain") or (IOS / "Config/Local.xcconfig").exists() or os.getenv("XCODE_XCCONFIG_FILE"):
        raise SystemExit("Dirty checkout or local build overrides. Use a clean release worktree.")


def uuids(path):
    result = set(re.findall(r"UUID: ([0-9A-Fa-f-]+)", output("xcrun", "dwarfdump", "--uuid", str(path))))
    if not result:
        raise RuntimeError(f"No UUID for {path.name}")
    return result


def check_archive(archive, version, build):
    app = archive / "Products/Applications/Snuffle.app"
    signatures = {}
    for bundle, identifier in [(app, "ai.snuffle.app"), (app / "PlugIns/SnuffleWidgets.appex", "ai.snuffle.app.widgets")]:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        if (info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (identifier, version, build):
            raise RuntimeError(f"Unexpected identifier or version in {bundle.name}")
        if bundle == app and info.get("ITSAppUsesNonExemptEncryption") is not False:
            raise RuntimeError("Missing export compliance declaration")
        if bundle == app and not info.get("SnuffleGitHubClientSecret"):
            raise RuntimeError("Missing GitHub sign-in configuration")
        plistlib.loads((bundle / "PrivacyInfo.xcprivacy").read_bytes())
        run("codesign", "--verify", "--deep", "--strict", str(bundle))
        binary = bundle / info["CFBundleExecutable"]
        if uuids(binary) != uuids(archive / "dSYMs" / (bundle.name + ".dSYM")):
            raise RuntimeError(f"Mismatched dSYM for {bundle.name}")
        signatures[bundle.name] = hashlib.sha256(binary.read_bytes()).hexdigest()
    return signatures


def archive(destination, build):
    secrets = IOS / "Config/Secrets.xcconfig"
    if secrets.exists():
        raise SystemExit("Use a fresh release worktree without a Secrets.xcconfig override.")
    try:
        run("bash", str(ROOT / "scripts/ios-secrets.sh"), str(IOS))
        run("xcodebuild", "archive", "-quiet", "-project", "Snuffle.xcodeproj", "-scheme", "Snuffle",
            "-configuration", "Release", "-destination", "generic/platform=iOS",
            "-archivePath", str(destination), "-derivedDataPath", str(IOS / "build/release/DerivedData"),
            "-onlyUsePackageVersionsFromResolvedFile", "-allowProvisioningUpdates",
            "CURRENT_PROJECT_VERSION=" + build, seconds=1800)
    finally:
        secrets.unlink(missing_ok=True)


def save(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n")
    tmp.replace(path)


def upload(archive_path, receipt, record):
    # A failure after transfer starts can mean Apple already has the binary.
    # Only retry a positively identified pre-transfer transport failure.
    for attempt in range(3):
        check_source(record["commit"])
        if check_archive(archive_path, record["version"], record["build"]) != record["binaries"]:
            raise SystemExit("Archive changed since verification")
        record["stage"] = "uploading"
        save(receipt, record)
        logs = IOS / "build/release"
        logs.mkdir(parents=True, exist_ok=True)
        log = logs / f"upload-{time.time_ns()}.log"
        print("Uploading. Private log:", log)
        with log.open("w") as stream:
            result = sp.run(["timeout", "-k", "30", "900", "xcodebuild", "-exportArchive", "-quiet",
                             "-archivePath", str(archive_path), "-exportOptionsPlist", "ExportOptions.plist",
                             "-exportPath", str(log.with_suffix(".export")), "-allowProvisioningUpdates"],
                            stdout=stream, stderr=sp.STDOUT)
        message = log.read_text(errors="replace")
        if result.returncode == 0:
            record.update(stage="accepted", acceptedAt=time.time())
            save(receipt, record)
            print("Upload accepted. Checking Team distribution.")
            return
        if not retryable(message) or attempt == 2:
            raise SystemExit("Upload unconfirmed. Inspect the private log and App Store Connect before any retry.")
        time.sleep(10 * (attempt + 1))


def retryable(message):
    return bool(re.search(r"TLS|SSL|network connection was lost|NSURLErrorDomain.*-100[139]", message, re.I)
                and not re.search(r"Uploading|uploaded|upload succeeded|upload instructions|processing", message, re.I))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", default=os.getenv("SNUFFLE_RELEASE_COMMIT"), required=not os.getenv("SNUFFLE_RELEASE_COMMIT"))
    parser.add_argument("--purchases", action="store_true")
    parser.add_argument("--smoke-only", action="store_true", help="No affected UI beyond the three smoke cases")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--status-only", action="store_true")
    mode.add_argument("--retry-upload", action="store_true", help="Only after confirming no matching upload exists")
    parser.add_argument("cases", nargs="*")
    args = parser.parse_intermixed_args()
    os.umask(0o077)
    os.chdir(IOS)
    commit = args.commit
    check_source(commit)
    primary = Path(output("git", "worktree", "list", "--porcelain").splitlines()[0].removeprefix("worktree "))
    if ROOT == primary:
        parser.error("Run from a separate worktree at the pinned SHA.")
    # Local tracking ref only. Never fetch or switch to a later main during a release.
    sp.run(["git", "merge-base", "--is-ancestor", commit, "refs/remotes/origin/main"], check=True)
    if output("git", "rev-parse", "--is-shallow-repository") != "false":
        parser.error("Full history is required for the build number")
    version = re.search(r'^    MARKETING_VERSION: "([0-9.]+)"$', Path("project.yml").read_text(), re.M)
    if not version:
        parser.error("Missing marketing version")
    version = version[1]
    build = output("git", "rev-list", "--count", commit)
    delivery = primary.parent / "deliveries" / f"testflight-{version}-{build}-{commit[:7]}"
    receipt = delivery / "receipt.json"
    signed = delivery / "Snuffle.xcarchive"
    print(f"Snuffle {version} ({build}), {commit} -> {delivery}")
    lock = Path(output("git", "rev-parse", "--git-common-dir")) / "snuffle-testflight.lock"
    with lock.open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.retry_upload or args.status_only:
            record = json.loads(receipt.read_text())
            if (record["commit"], record["version"], record["build"]) != (commit, version, build):
                parser.error("Receipt mismatch")
            if args.retry_upload and record["stage"] not in ("archived", "uploading"):
                parser.error("Already accepted. Use --status-only.")
        else:
            if delivery.exists():
                parser.error("Existing delivery. Inspect its receipt and resume without rebuilding.")
            if bool(args.cases) == args.smoke_only:
                parser.error("Pass affected UI test names or explicitly select --smoke-only.")
            record = dict(commit=commit, version=version, build=build, startedAt=time.time())
            checks = ["quick", "--reuse", *(["--purchases"] if args.purchases else []), *args.cases]
            record["verification"] = ios_verify.main(checks)
            if not record["verification"]["passed"] or record["verification"]["commit"] != commit:
                raise SystemExit("No successful verification for this commit")
            check_source(commit)
            start = time.monotonic()
            temp = IOS / "build/release" / f"{build}-{time.time_ns()}.xcarchive"
            archive(temp, build)
            check_source(commit)
            record["binaries"] = check_archive(temp, version, build)
            record.update(stage="archived", archiveSeconds=round(time.monotonic() - start, 1))
            delivery.mkdir(parents=True, mode=0o700)
            run("agent-storage", "protect", "--path", str(delivery))
            temp.rename(signed)
            save(receipt, record)
        if not args.status_only:
            record["uploadStartedAt"] = time.time()
            upload(signed, receipt, record)
        try:
            state = testflight_status.wait(version, build)
        except (KeyError, ValueError, TypeError, OSError, sp.SubprocessError):
            state = "CHECK_TEAM_IN_BROWSER"
        if state != "TESTING":
            print(f"{state}: verify this exact build in TestFlight > Team > Builds. Do not upload again.")
            return 3
        record.update(stage="testing", confirmedAt=time.time())
        save(receipt, record)
        print(f"Team is testing Snuffle {version} ({build})")


if __name__ == "__main__":
    raise SystemExit(main())
