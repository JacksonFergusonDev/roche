"""Assemble Roche.app from a built executable and sign it.

Notifications and login items need a real app bundle, so `just bundle` builds
the release executable and runs this script to wrap it.

macOS remembers permissions such as Full Disk Access by the app's signature.
With the "Roche Local Signing" identity (`just signing`) the signature stays the
same across builds, so permissions survive a rebuild. Without it the bundle is
signed ad hoc, and every build looks like a new app to macOS.
"""

from __future__ import annotations

import argparse
import plistlib
import shutil
import subprocess
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parent.parent


def make_info_plist(template: Path, version: str) -> dict[str, Any]:
    """Return the template's Info.plist with the version filled in."""
    with template.open("rb") as f:
        info: dict[str, Any] = plistlib.load(f)
    info["CFBundleShortVersionString"] = version
    info["CFBundleVersion"] = version
    return info


def assemble(executable: Path, template: Path, version: str, out: Path) -> Path:
    """Create `out` (an .app directory) containing the executable and Info.plist."""
    info = make_info_plist(template, version)
    name = str(info["CFBundleExecutable"])
    if out.exists():
        shutil.rmtree(out)
    macos = out / "Contents" / "MacOS"
    macos.mkdir(parents=True)
    (out / "Contents" / "Resources").mkdir()
    shutil.copy2(executable, macos / name)
    with (out / "Contents" / "Info.plist").open("wb") as f:
        plistlib.dump(info, f)
    return out


LOCAL_IDENTITY = "Roche Local Signing"


def has_identity(find_identity_output: str, name: str = LOCAL_IDENTITY) -> bool:
    """Whether `security find-identity -p codesigning` output lists `name`."""
    return f'"{name}"' in find_identity_output


def sign(bundle: Path) -> None:
    """Sign with the local identity when it exists, otherwise ad hoc."""
    listing = subprocess.run(
        ["security", "find-identity", "-p", "codesigning"],
        capture_output=True,
        text=True,
        check=False,
    ).stdout
    identity = LOCAL_IDENTITY if has_identity(listing) else "-"
    if identity == "-":
        print(
            "Signing ad hoc: macOS will forget Roche's permissions on every build. "
            "Run `just signing` once to keep them."
        )
    subprocess.run(
        ["codesign", "--force", "--sign", identity, "--timestamp=none", str(bundle)],
        check=True,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--executable", type=Path, required=True)
    parser.add_argument("--version", default="0.0.0")
    parser.add_argument(
        "--template", type=Path, default=REPO / "Resources" / "Info.plist"
    )
    parser.add_argument("--out", type=Path, default=REPO / "build" / "Roche.app")
    parser.add_argument("--no-sign", action="store_true")
    args = parser.parse_args()

    bundle = assemble(args.executable, args.template, args.version, args.out)
    if not args.no_sign:
        sign(bundle)
    print(bundle)


if __name__ == "__main__":
    main()
