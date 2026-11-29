#!/usr/bin/env python3
"""Focused fail-closed regression: missing signing identity preserves both apps."""
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="clarity-signing-failure-") as directory:
    root = Path(directory)
    work, home = root / "work", root / "home"
    for path in (work / "scripts", work / "Sources", work / "Resources", work / "build/Clarity.app",
                 home / "Applications/Clarity.app", root / "bin"):
        path.mkdir(parents=True)
    for name in ("build.sh", "install.sh", "signing.py"):
        shutil.copy2(repo / "scripts" / name, work / "scripts" / name)
    for name in ("index.html", "app.js", "styles.css", "Info.plist"):
        shutil.copy2(repo / "Resources" / name, work / "Resources" / name)
    original_build = work / "build/Clarity.app/original"
    original_installed = home / "Applications/Clarity.app/original"
    original_build.write_text("previous build\n")
    original_installed.write_text("previous installed app\n")
    # Compile is deliberately replaced only inside this temporary regression sandbox.
    compiler = root / "bin/xcrun"
    compiler.write_text('#!/bin/sh\nfor arg do last="$arg"; done\nprintf "unsigned fixture" > "$last"\n')
    compiler.chmod(0o700)
    env = dict(os.environ, HOME=str(home), PATH=str(root / "bin") + ":" + os.environ["PATH"])
    for script in ("build.sh", "install.sh"):
        result = subprocess.run(["/bin/zsh", str(work / "scripts" / script)], env=env, capture_output=True, text=True)
        assert result.returncode != 0, f"{script} unexpectedly accepted missing identity"
        assert "Persistent signing identity missing" in result.stderr, result.stderr
        assert original_build.read_text() == "previous build\n"
        assert original_installed.read_text() == "previous installed app\n"
        assert not list((work / "build").glob(".clarity-build.*")), "candidate cleanup failed"
    # Exercise rollback after a staged candidate passes but final installed verification fails.
    info = home / "Applications/Clarity.app/Contents/Info.plist"
    info.parent.mkdir()
    info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.clarity.overlay"}))
    signer = work / "scripts/signing.py"
    signer.write_text("#!/usr/bin/env python3\nimport os, sys\nfrom pathlib import Path\n"
                      "target=Path(sys.argv[2])\n"
                      "sys.exit(1 if sys.argv[1] == 'verify' and target.parent == Path(os.environ['HOME'])/'Applications' else 0)\n")
    result = subprocess.run(["/bin/zsh", str(work / "scripts/install.sh")], env=env, capture_output=True, text=True)
    assert result.returncode != 0, "install unexpectedly accepted failed final verification"
    assert original_installed.read_text() == "previous installed app\n", "rollback lost original app"
    backups = list((work / "build/install-backups").glob("*/Clarity.app/original"))
    assert len(backups) == 1 and backups[0].read_text() == "previous installed app\n"
    assert not list((home / "Applications").glob(".clarity-install.*")), "install stage cleanup failed"
    print("PASS: final verification failure restores original installed app and retains rollback copy")
    print("PASS: build and install fail closed with missing identity; previous build and installed app preserved; candidate stages cleaned")
