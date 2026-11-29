#!/usr/bin/env python3
"""Persistent local Clarity signing. Never creates trust settings or ad-hoc signatures."""
import argparse
from contextlib import contextmanager, nullcontext
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import shlex
import signal
import subprocess
import sys
import tempfile

IDENTIFIER = "local.clarity.overlay"
SERVICE = "local.clarity.overlay.local-signing-keychain"
ACCOUNT = "keychain-unlock"
ROOT = Path.home() / "Library/Application Support/Clarity/Signing"
CONFIG = ROOT / "identity.json"
PENDING = ROOT / "identity.pending.json"
SECURITY = "/usr/bin/security"
CODESIGN = "/usr/bin/codesign"


def run(args, **kwargs):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30, **kwargs)
    if result.returncode:
        # Do not leak subprocess input, environment, password or key material.
        raise RuntimeError(f"{Path(args[0]).name} {args[1] if len(args) > 1 else ''} failed (exit {result.returncode}); signing stopped")
    return result.stdout


def secure_security(args):
    """Passwords travel on stdin, never shell history or process arguments."""
    command = " ".join(shlex.quote(str(arg)) for arg in args) + "\n"
    result = subprocess.run([SECURITY, "-i"], input=command.encode(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
    # security -i can report an individual command failure while exiting zero.
    # Every mutation below is independently verified using a read or real signing.
    if result.returncode:
        raise RuntimeError("Keychain operation failed; signing stopped")


def read_config(path=CONFIG):
    if not path.is_file():
        raise RuntimeError("Persistent signing identity missing. Run scripts/signing.py provision once; no ad-hoc fallback is permitted")
    config = json.loads(path.read_text())
    fingerprint = config.get("sha1", "")
    if len(fingerprint) != 40 or any(c not in "0123456789ABCDEF" for c in fingerprint):
        raise RuntimeError("Invalid pinned certificate fingerprint")
    if Path(config.get("keychain", "")) != ROOT / "Clarity-signing.keychain-db":
        raise RuntimeError("Unexpected signing keychain; refusing to sign")
    return config


def unlock(config):
    password = run([SECURITY, "find-generic-password", "-s", SERVICE, "-a", ACCOUNT, "-w"]).decode().strip()
    if not password:
        raise RuntimeError("Signing keychain unlock credential missing")
    secure_security(["unlock-keychain", "-p", password, config["keychain"]])
    certs = run([SECURITY, "find-certificate", "-a", "-Z", config["keychain"]]).decode()
    if f"SHA-1 hash: {config['sha1']}" not in certs:
        raise RuntimeError("Pinned signing certificate missing from dedicated keychain")


def requirement(config):
    return f'identifier "{IDENTIFIER}" and certificate leaf = H"{config["sha1"].lower()}"'


def verify(path, config):
    run([CODESIGN, "--verify", "--strict", "--verbose=2", "-R", "=" + requirement(config), str(path)])
    output = subprocess.run([CODESIGN, "-d", "-r-", str(path)], capture_output=True, text=True)
    if output.returncode or f'designated => {requirement(config)}' not in (output.stdout + output.stderr):
        raise RuntimeError("Designated requirement differs from pinned certificate-bound requirement")


@contextmanager
def signing_search_list(config, *, provisioning=False):
    """Serialize Clarity signers, unlock temporarily, and always attempt relocking.

    The security CLI has no atomic search-list update: external writers can race
    either read/replace pair. Re-read rather than restoring a stale snapshot.
    """
    lock_path = ROOT / "signing.lock"
    with lock_path.open("a") as lock:
        os.chmod(lock_path, 0o600)
        fcntl.flock(lock, fcntl.LOCK_EX)
        terminating = False
        cleaning = False
        added = False
        previous_handler = signal.getsignal(signal.SIGTERM)

        def terminate(signum, frame):
            nonlocal terminating
            terminating = True
            if not cleaning:
                # subprocess.run kills and reaps its child on BaseException.
                raise SystemExit(128 + signum)

        def prepare():
            nonlocal added
            unlock(config)
            current = shlex.split(run([SECURITY, "list-keychains", "-d", "user"]).decode())
            if config["keychain"] not in current:
                # Mark before mutation, including an interrupted CLI write.
                added = True
                run([SECURITY, "list-keychains", "-d", "user", "-s", *current, config["keychain"]])

        signal.signal(signal.SIGTERM, terminate)
        try:
            if provisioning:
                # create-keychain can itself add the new chain to the list.
                current = shlex.split(run([SECURITY, "list-keychains", "-d", "user"]).decode())
                added = config["keychain"] not in current
            else:
                prepare()
            yield prepare
        finally:
            cleaning = True
            cleanup_errors = []
            try:
                if added:
                    try:
                        current = shlex.split(run([SECURITY, "list-keychains", "-d", "user"]).decode())
                        if config["keychain"] in current:
                            run([SECURITY, "list-keychains", "-d", "user", "-s",
                                 *[item for item in current if item != config["keychain"]]])
                    except (RuntimeError, OSError, subprocess.TimeoutExpired):
                        cleanup_errors.append("user search-list cleanup failed")
                # Never lock login or another unrelated keychain. Attempt this
                # even when unlocking, signing, or search-list cleanup failed.
                try:
                    run([SECURITY, "lock-keychain", config["keychain"]])
                except (RuntimeError, OSError, subprocess.TimeoutExpired):
                    cleanup_errors.append("dedicated signing keychain relock failed")
            finally:
                signal.signal(signal.SIGTERM, previous_handler)
            if cleanup_errors:
                raise RuntimeError("; ".join(cleanup_errors))
            if terminating:
                raise SystemExit(128 + signal.SIGTERM)


def sign(path, config, *, _provisioning_scope=None):
    path = Path(path)
    if path.suffix == ".app":
        with (path / "Contents/Info.plist").open("rb") as stream:
            if plistlib.load(stream).get("CFBundleIdentifier") != IDENTIFIER:
                raise RuntimeError("Refusing to sign app with unexpected bundle identifier")
    if _provisioning_scope is not None:
        _provisioning_scope()
    with (nullcontext() if _provisioning_scope is not None else signing_search_list(config)):
        run([CODESIGN, "--force", "--sign", config["sha1"], "--keychain", config["keychain"],
             "--timestamp=none", "--identifier", IDENTIFIER, "--requirements", f'=designated => {requirement(config)}', str(path)])
        verify(path, config)


def provision():
    if CONFIG.exists():
        config = read_config()
        with signing_search_list(config):
            pass
        print(f"Reusing pinned signing identity {config['sha1']}")
        return
    if PENDING.is_file():
        config = read_config(PENDING)
        with tempfile.TemporaryDirectory(prefix="clarity-signing-resume-") as directory:
            source = Path(directory) / "probe.c"
            source.write_text("int main(void) { return 0; }\n")
            binary = Path(directory) / "probe"
            run(["/usr/bin/xcrun", "clang", "-arch", "arm64", str(source), "-o", str(binary)])
            sign(binary, config)
        PENDING.replace(CONFIG)
        print(f"Resumed persistent signing identity {config['sha1']}")
        return
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(ROOT, 0o700)
    keychain = ROOT / "Clarity-signing.keychain-db"
    if keychain.exists():
        raise RuntimeError("Unconfigured dedicated keychain already exists; inspect before provisioning; no identity replacement attempted")
    # Refuse overwriting an unrelated/pre-existing credential.
    existing = subprocess.run([SECURITY, "find-generic-password", "-s", SERVICE, "-a", ACCOUNT], capture_output=True)
    if existing.returncode == 0:
        raise RuntimeError("Signing unlock credential already exists without configuration; inspect before provisioning")
    password = secrets.token_urlsafe(48)
    p12_password = secrets.token_urlsafe(48)
    openssl = "/opt/homebrew/bin/openssl" if Path("/opt/homebrew/bin/openssl").is_file() else "/usr/bin/openssl"
    with tempfile.TemporaryDirectory(prefix="clarity-signing-") as directory:
        temp = Path(directory)
        env = dict(os.environ, CLARITY_KEY_PASS=p12_password)
        cert, key, p12 = temp / "certificate.pem", temp / "private-encrypted.pem", temp / "identity.p12"
        # The only private-key file is encrypted, in a mode-0700 temporary directory.
        run([openssl, "req", "-new", "-newkey", "rsa:2048", "-x509", "-sha256", "-days", "3650",
             "-subj", "/CN=Clarity Persistent Local Signing/", "-addext", "basicConstraints=critical,CA:FALSE",
             "-addext", "keyUsage=critical,digitalSignature", "-addext", "extendedKeyUsage=critical,codeSigning",
             "-keyout", str(key), "-out", str(cert), "-passout", "env:CLARITY_KEY_PASS"], env=env)
        der = run([openssl, "x509", "-in", str(cert), "-outform", "DER"])
        fingerprint = hashlib.sha1(der).hexdigest().upper()
        # Legacy P12 encryption is required by the macOS Security import implementation.
        run([openssl, "pkcs12", "-export", "-legacy", "-inkey", str(key), "-in", str(cert),
             "-out", str(p12), "-passin", "env:CLARITY_KEY_PASS", "-passout", "env:CLARITY_KEY_PASS"], env=env)
        with signing_search_list({"keychain": str(keychain), "sha1": fingerprint}, provisioning=True) as prepare:
            if keychain.exists():
                raise RuntimeError("Dedicated keychain appeared during provisioning; refusing replacement")
            secure_security(["create-keychain", "-p", password, str(keychain)])
            if not keychain.exists():
                raise RuntimeError("Dedicated signing keychain creation failed")
            os.chmod(keychain, 0o600)
            secure_security(["unlock-keychain", "-p", password, str(keychain)])
            secure_security(["import", str(p12), "-k", str(keychain), "-f", "pkcs12", "-P", p12_password,
                             "-x", "-T", CODESIGN])
            # Scope partition edits ONLY to this dedicated signing keychain, never login.
            secure_security(["set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", password, str(keychain)])
            secure_security(["add-generic-password", "-s", SERVICE, "-a", ACCOUNT, "-w", password,
                             "-T", SECURITY])
            config = {"sha1": fingerprint, "keychain": str(keychain), "identifier": IDENTIFIER}
            PENDING.write_text(json.dumps(config, indent=2) + "\n")
            os.chmod(PENDING, 0o600)
            # Prove usability before publishing the pinned public configuration.
            source = temp / "probe.c"
            source.write_text("int main(void) { return 0; }\n")
            run(["/usr/bin/xcrun", "clang", "-arch", "arm64", str(source), "-o", str(temp / "probe")])
            sign(temp / "probe", config, _provisioning_scope=prepare)
            PENDING.replace(CONFIG)
    print(f"Provisioned persistent signing identity {fingerprint}; no trust settings changed")


def durability_test(destination):
    config = read_config()
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="clarity-signature-test-") as directory:
        temp = Path(directory)
        details = []
        for index in (1, 2):
            source = temp / f"fixture{index}.c"
            binary = temp / f"fixture{index}"
            source.write_text(f"int main(void) {{ return {index}; }}\n")
            run(["/usr/bin/xcrun", "clang", "-arch", "arm64", str(source), "-o", str(binary)])
            sign(binary, config)
            detail = subprocess.run([CODESIGN, "-d", "-vvv", "-r-", str(binary)], capture_output=True, text=True)
            if detail.returncode:
                raise RuntimeError("Could not inspect signed fixture")
            details.append(detail.stdout + detail.stderr)
        requirements = [next(line for line in info.splitlines() if line.startswith("designated => ")) for info in details]
        hashes = [next(line for line in info.splitlines() if line.startswith("CDHash=")) for info in details]
        if requirements[0] != requirements[1] or hashes[0] == hashes[1]:
            raise RuntimeError("Durability test did not produce distinct hashes with equal requirements")
        original = requirements[0].split("designated => ", 1)[1]
        for index in (1, 2):
            run([CODESIGN, "--verify", "--strict", "-R", "=" + original, str(temp / f"fixture{index}")])
        # Generate a genuine separate certificate without importing it or changing trust.
        foreign_pass = secrets.token_urlsafe(48)
        env = dict(os.environ, CLARITY_FOREIGN_PASS=foreign_pass)
        openssl = "/opt/homebrew/bin/openssl" if Path("/opt/homebrew/bin/openssl").is_file() else "/usr/bin/openssl"
        run([openssl, "req", "-new", "-newkey", "rsa:2048", "-x509", "-sha256", "-days", "1",
             "-subj", "/CN=Clarity Negative Signing Fixture/", "-addext", "keyUsage=critical,digitalSignature",
             "-addext", "extendedKeyUsage=critical,codeSigning", "-keyout", str(temp / "foreign-key.pem"),
             "-out", str(temp / "foreign-cert.pem"), "-passout", "env:CLARITY_FOREIGN_PASS"], env=env)
        der = run([openssl, "x509", "-in", str(temp / "foreign-cert.pem"), "-outform", "DER"])
        foreign_hash = hashlib.sha1(der).hexdigest().upper()
        foreign_requirement = f'identifier "{IDENTIFIER}" and certificate leaf = H"{foreign_hash.lower()}"'
        rejected = subprocess.run([CODESIGN, "--verify", "--strict", "-R", "=" + foreign_requirement,
                                   str(temp / "fixture1")], capture_output=True)
        if rejected.returncode == 0:
            raise RuntimeError("Primary binary unexpectedly satisfied foreign certificate requirement")
        # This isolated negative-test fixture is deliberately ad-hoc; never a build fallback.
        impostor = temp / "fixture-adhoc"
        impostor.write_bytes((temp / "fixture1").read_bytes())
        impostor.chmod(0o700)
        run([CODESIGN, "--force", "--sign", "-", "--identifier", IDENTIFIER,
             "--requirements", f'=designated => identifier "{IDENTIFIER}"', str(impostor)])
        run([CODESIGN, "--verify", "--strict", str(impostor)])
        adhoc_rejected = subprocess.run([CODESIGN, "--verify", "--strict", "-R", "=" + original,
                                         str(impostor)], capture_output=True)
        if adhoc_rejected.returncode == 0:
            raise RuntimeError("Same-identifier ad-hoc binary unexpectedly satisfied pinned requirement")
        report = (f"Pinned certificate: {config['sha1']}\n{hashes[0]}\n{hashes[1]}\n{requirements[0]}\n"
                  "Distinct binary contents: PASS\nEqual designated requirements: PASS\n"
                  "Both binaries satisfy original requirement: PASS\n"
                  f"Real separate certificate fingerprint: {foreign_hash}\nPrimary binary rejects foreign-certificate requirement: PASS (exit {rejected.returncode})\n"
                  f"Same-identifier ad-hoc fixture rejected by primary DR: PASS (exit {adhoc_rejected.returncode})\n"
                  "No foreign certificate was trusted, imported, or used to sign a binary.\n"
                  "This fixture test performs no screen capture, TCC changes, or trust settings changes.\n")
        (destination / "signature-durability.txt").write_text(report)
        print(report, end="")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["provision", "sign", "verify", "test"])
    parser.add_argument("path", nargs="?")
    args = parser.parse_args()
    if args.command == "provision":
        provision()
    elif not args.path:
        parser.error("path required")
    elif args.command == "test":
        durability_test(Path(args.path))
    else:
        config = read_config()
        (sign if args.command == "sign" else verify)(Path(args.path), config)


if __name__ == "__main__":
    try:
        main()
    except subprocess.TimeoutExpired:
        print("Signing stopped: operation timed out; any macOS authorization prompt must be handled by the user", file=sys.stderr)
        sys.exit(1)
    except (RuntimeError, OSError, ValueError) as error:
        print(f"Signing failed: {error}", file=sys.stderr)
        sys.exit(1)
