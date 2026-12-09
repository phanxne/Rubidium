#!/usr/bin/env python3
"""
sim-installd: installs IPAs that Rubidium signed in the iOS Simulator.

Rubidium, running in the simulator, cannot hand an IPA to the system installer
the way it does on a phone. Instead it drops the signed IPA into a folder on
this Mac and waits. This daemon picks it up and does what installd would do on
a device:

  1. Checks the signature (codesign --verify --deep --strict).
  2. Checks the embedded provisioning profile: not expired, issued for the
     certificate that signed the app, entitlements the profile allows, and
     (with --device) that the device's UDID is provisioned. The bundle
     identifier may differ from the profile's App ID, as it may on a phone.
  3. Checks every app extension the same way, against the app's profile if it
     has none of its own.

If those pass, it rewrites the Mach-O binaries for the simulator platform,
signs them ad hoc and installs the app with `simctl install`, so it appears on
the simulator's home screen like an app installed on a phone.

Usage:
    Tools/sim-installd/sim-installd.py [--device UDID] [--launch] [--check-only]

--device     Also require this device UDID to be in the profile, as installd
             on that phone would. Defaults to $RUBIDIUM_DEVICE_UDID if set.
--launch     Launch the app after installing, and report whether it stays up.
             An app that quits still counts as installed.
--check-only Run the checks but do not install.
"""

import argparse
import datetime
import fnmatch
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import traceback
import zipfile
from pathlib import Path

INBOX = Path.home() / "Library/Application Support/Rubidium/sim-installd"
HEARTBEAT = INBOX / "heartbeat"

# LC_BUILD_VERSION platform numbers.
PLATFORM_IOSSIMULATOR = 7


class Rejected(Exception):
    """An install installd would refuse, with the reason it would give."""


def run(*args, check=True, input=None):
    result = subprocess.run(args, capture_output=True, input=input)
    if check and result.returncode != 0:
        raise RuntimeError(f"{args[0]} failed: {result.stderr.decode(errors='replace').strip()}")
    return result


# --------------------------------------------------------------------------
# Checks
# --------------------------------------------------------------------------

def read_profile(bundle):
    path = bundle / "embedded.mobileprovision"
    if not path.exists():
        raise Rejected(f"{bundle.name} has no embedded.mobileprovision "
                       "(installd: ApplicationVerificationFailed, no profile).")
    decoded = run("security", "cms", "-D", "-i", str(path)).stdout
    return plistlib.loads(decoded)


def read_entitlements(bundle):
    out = run("codesign", "-d", "--entitlements", "-", "--xml", str(bundle), check=False).stdout
    if not out.strip():
        return {}
    start = out.find(b"<?xml")
    return plistlib.loads(out[start:]) if start >= 0 else {}


def signing_leaf_der(bundle, scratch):
    prefix = scratch / f"cert-{bundle.name}-"
    run("codesign", "-d", f"--extract-certificates={prefix}", str(bundle), check=False)
    leaf = Path(f"{prefix}0")
    return leaf.read_bytes() if leaf.exists() else None


def cert_dates(der):
    out = run("openssl", "x509", "-inform", "DER", "-noout", "-enddate", "-subject",
              input=der).stdout.decode()
    end = subject = ""
    for line in out.splitlines():
        if line.startswith("notAfter="):
            end = line.split("=", 1)[1]
        elif line.startswith("subject="):
            subject = line.split("=", 1)[1].strip()
    expires = datetime.datetime.strptime(end, "%b %d %H:%M:%S %Y %Z").replace(
        tzinfo=datetime.timezone.utc)
    return expires, subject


def allowed(value, pattern):
    """Whether an entitlement value is permitted by the profile's value."""
    if isinstance(pattern, str) and isinstance(value, str):
        return fnmatch.fnmatchcase(value, pattern)
    if isinstance(pattern, list):
        values = value if isinstance(value, list) else [value]
        return all(any(allowed(v, p) for p in pattern) for v in values)
    if isinstance(pattern, str) and isinstance(value, list):
        return all(allowed(v, pattern) for v in value)
    return value == pattern


def check_bundle(bundle, scratch, device, log, main_id=None, main_profile=None):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    bundle_id = info.get("CFBundleIdentifier", "")
    name = bundle.name
    log(f"{name}: {bundle_id}")

    if main_id and not bundle_id.startswith(main_id + "."):
        raise Rejected(f"{name}: extension identifier {bundle_id} is not prefixed by the app's "
                       f"{main_id} (installd: AppexBundleIDNotPrefixed).")

    # zsign puts the profile in the app only, so an extension is checked against
    # that one. Not yet confirmed on a phone: issue #9.
    if main_profile is not None and not (bundle / "embedded.mobileprovision").exists():
        profile = main_profile
        log("  no profile of its own, checked against the app's "
            "(not confirmed on a phone)")
    else:
        profile = read_profile(bundle)
    now = datetime.datetime.now(datetime.timezone.utc)
    expiry = profile["ExpirationDate"]
    if expiry.tzinfo is None:
        expiry = expiry.replace(tzinfo=datetime.timezone.utc)
    if expiry < now:
        raise Rejected(f"{name}: profile \"{profile.get('Name')}\" expired {expiry:%Y-%m-%d}.")
    log(f"  profile \"{profile.get('Name')}\", team {profile.get('TeamIdentifier', ['?'])[0]}, "
        f"expires {expiry:%Y-%m-%d}")

    leaf = signing_leaf_der(bundle, scratch)
    if leaf is None:
        raise Rejected(f"{name}: not signed with a certificate.")
    cert_expiry, subject = cert_dates(leaf)
    if cert_expiry < now:
        raise Rejected(f"{name}: signing certificate expired {cert_expiry:%Y-%m-%d}.")
    if leaf not in profile.get("DeveloperCertificates", []):
        raise Rejected(f"{name}: signed by a certificate the profile does not include "
                       "(installd: ApplicationVerificationFailed, cert not in profile).")
    log(f"  signed by {subject}, certificate expires {cert_expiry:%Y-%m-%d}")

    if device and not profile.get("ProvisionsAllDevices"):
        if device not in profile.get("ProvisionedDevices", []):
            raise Rejected(f"{name}: device {device} is not in the profile's ProvisionedDevices "
                           "(installd: ApplicationVerificationFailed, unprovisioned device).")
        log(f"  device {device} is provisioned")

    granted = profile.get("Entitlements", {})
    ents = read_entitlements(bundle)
    app_identifier = ents.get("application-identifier", "")
    prefix = (profile.get("ApplicationIdentifierPrefix") or [""])[0]
    if not app_identifier:
        raise Rejected(f"{name}: no application-identifier entitlement.")
    # Not a rejection: iOS installs an app whose bundle identifier differs from
    # the profile's App ID, and signing a whole library with one exact-ID
    # profile relies on it. See AppIDBudget.swift.
    if app_identifier != f"{prefix}.{bundle_id}":
        log(f"  signed as {app_identifier}, which differs from the bundle identifier (allowed)")
    for key, value in ents.items():
        if key not in granted:
            raise Rejected(f"{name}: entitlement {key} is not in the profile "
                           "(installd: ApplicationVerificationFailed, entitlement not allowed).")
        if not allowed(value, granted[key]):
            raise Rejected(f"{name}: entitlement {key}={value!r} is outside the profile's "
                           f"{granted[key]!r}.")
    log(f"  {len(ents)} entitlements, all allowed by the profile")
    return bundle_id, profile


def check_app(app, scratch, device, log):
    verify = run("codesign", "--verify", "--deep", "--strict", str(app), check=False)
    if verify.returncode != 0:
        detail = " ".join(verify.stderr.decode(errors="replace").split())
        raise Rejected(f"Signature does not verify: {detail}")
    log("Signature verifies (codesign --verify --deep --strict).")

    main_id, main_profile = check_bundle(app, scratch, device, log)
    for appex in sorted(app.glob("PlugIns/*.appex")) + sorted(app.glob("Extensions/*.appex")):
        check_bundle(appex, scratch, device, log, main_id=main_id, main_profile=main_profile)
    return main_id


# --------------------------------------------------------------------------
# Converting for the simulator
# --------------------------------------------------------------------------

def is_macho(path):
    try:
        with open(path, "rb") as f:
            magic = f.read(4)
    except OSError:
        return False
    return magic in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca")


def encrypted(path):
    out = run("otool", "-l", str(path), check=False).stdout.decode(errors="replace")
    return any(line.strip() == "cryptid 1" for line in out.splitlines())


def convert_binary(path, log):
    archs = run("lipo", "-archs", str(path), check=False).stdout.decode().split()
    if "arm64" not in archs:
        raise Rejected(f"{path.name} has no arm64 slice ({' '.join(archs) or 'unknown'}).")
    if len(archs) > 1:
        run("lipo", str(path), "-thin", "arm64", "-output", str(path))
    if encrypted(path):
        raise Rejected(f"{path.name} is still FairPlay-encrypted, so it cannot run outside the "
                       "device it was bought on. Use a decrypted IPA.")
    tmp = path.with_name(path.name + ".sim")
    run("vtool", "-set-build-version", str(PLATFORM_IOSSIMULATOR), "15.0", "18.0",
        "-replace", "-output", str(tmp), str(path))
    tmp.replace(path)


def convert_for_simulator(app, scratch, log):
    binaries = [p for p in app.rglob("*") if p.is_file() and not p.is_symlink() and is_macho(p)]
    for binary in binaries:
        run("codesign", "--remove-signature", str(binary), check=False)
        convert_binary(binary, log)
    log(f"Rewrote {len(binaries)} Mach-O binaries for the simulator.")

    # Innermost first, the app itself last, so each seal covers signed contents.
    bundles = sorted({p for p in app.rglob("*")
                      if p.suffix in (".framework", ".appex", ".dylib", ".app") and p != app},
                     key=lambda p: len(p.parts), reverse=True)
    for bundle in bundles:
        run("codesign", "-f", "-s", "-", str(bundle), check=False)
    ents = read_entitlements(app)
    ent_file = scratch / "entitlements.plist"
    ent_file.write_bytes(plistlib.dumps(ents))
    run("codesign", "-f", "-s", "-", "--entitlements", str(ent_file), str(app))
    log("Signed ad hoc for the simulator.")


# --------------------------------------------------------------------------
# Requests
# --------------------------------------------------------------------------

def launch_problem(udid, bundle_id, log):
    """Launches the app. Returns what went wrong, or None if it stays up."""
    launched = run("xcrun", "simctl", "launch", udid, bundle_id, check=False)
    if launched.returncode != 0:
        return "It would not launch: " + launched.stderr.decode(errors="replace").strip()
    pid = launched.stdout.decode().split(":")[-1].strip()
    time.sleep(3)
    alive = run("xcrun", "simctl", "spawn", udid, "launchctl", "list", check=False).stdout.decode()
    if pid in [line.split("\t")[0] for line in alive.splitlines()]:
        log(f"Launched (pid {pid}) and still running after three seconds.")
        return None

    # dyld names the missing library on the console and nowhere easier to read.
    try:
        again = subprocess.run(["xcrun", "simctl", "launch", "--console", udid, bundle_id],
                               capture_output=True, timeout=10)
        output = (again.stdout + again.stderr).decode(errors="replace")
    except subprocess.TimeoutExpired:
        output = ""
    missing = [line.split("Library not loaded:")[1].strip()
               for line in output.splitlines() if "Library not loaded:" in line]
    if missing:
        return f"It quit on launch because the simulator could not load {missing[0]}."
    return "It quit within three seconds of launching."


def handle(folder, args):
    lines = []

    def log(line):
        lines.append(line)
        print(f"  {line}", flush=True)

    request = json.loads((folder / "request.json").read_text())
    print(f"[{time.strftime('%H:%M:%S')}] {request.get('title')} {request.get('version')}",
          flush=True)
    ok, message = False, ""
    scratch = Path(tempfile.mkdtemp(prefix="sim-installd-"))
    try:
        with zipfile.ZipFile(folder / "app.ipa") as z:
            z.extractall(scratch / "x")
        apps = list((scratch / "x/Payload").glob("*.app"))
        if len(apps) != 1:
            raise Rejected(f"The IPA has {len(apps)} apps in Payload, not one.")
        app = apps[0]

        bundle_id = check_app(app, scratch, args.device, log)
        log("installd would accept this app.")

        if args.check_only:
            ok, message = True, "Checks passed (not installed: --check-only)."
        else:
            convert_for_simulator(app, scratch, log)
            udid = request.get("simulatorUDID") or "booted"
            run("xcrun", "simctl", "install", udid, str(app))
            log(f"Installed on simulator {udid}.")
            message = f"Installed {request.get('title')} in the simulator."
            if args.launch:
                problem = launch_problem(udid, bundle_id, log)
                if problem:
                    # Installed all the same. An app built for a phone can need
                    # libraries the simulator does not have.
                    log(problem)
                    message += f" {problem}"
                else:
                    message = f"Installed and launched {request.get('title')} in the simulator."
            ok = True
    except Rejected as e:
        message = str(e)
    except Exception as e:  # noqa: BLE001 - report anything to the app
        message = f"sim-installd error: {e}"
        traceback.print_exc()
    finally:
        shutil.rmtree(scratch, ignore_errors=True)

    print(f"  -> {'OK' if ok else 'REJECTED'}: {message}", flush=True)
    result = {"ok": ok, "message": message, "log": lines}
    tmp = folder / "result.json.tmp"
    tmp.write_text(json.dumps(result))
    tmp.replace(folder / "result.json")
    (folder / "app.ipa").unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--device", default=os.environ.get("RUBIDIUM_DEVICE_UDID"))
    parser.add_argument("--launch", action="store_true")
    parser.add_argument("--check-only", action="store_true")
    args = parser.parse_args()

    INBOX.mkdir(parents=True, exist_ok=True)
    print(f"sim-installd watching {INBOX}"
          + (f", requiring device {args.device}" if args.device else ""), flush=True)
    while True:
        HEARTBEAT.touch()
        for folder in sorted(INBOX.iterdir()):
            if (folder.is_dir() and (folder / "request.json").exists()
                    and not (folder / "result.json").exists()):
                handle(folder, args)
            elif folder.is_dir() and (folder / "result.json").exists():
                # Answered more than an hour ago: the app has long read it.
                if time.time() - (folder / "result.json").stat().st_mtime > 3600:
                    shutil.rmtree(folder, ignore_errors=True)
        time.sleep(1)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
