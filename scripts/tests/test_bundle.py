import plistlib
from pathlib import Path

from bundle import REPO, assemble, make_info_plist

TEMPLATE = REPO / "Resources" / "Info.plist"


def test_info_plist_sets_version_and_agent_keys() -> None:
    info = make_info_plist(TEMPLATE, "1.2.3")
    assert info["CFBundleShortVersionString"] == "1.2.3"
    assert info["CFBundleVersion"] == "1.2.3"
    assert info["LSUIElement"] is True
    assert info["CFBundleIdentifier"] == "me.jacksonferguson.roche"


def test_assemble_lays_out_bundle(tmp_path: Path) -> None:
    executable = tmp_path / "Roche"
    executable.write_bytes(b"\x00")
    out = tmp_path / "Roche.app"
    (out / "stale").mkdir(parents=True)

    assemble(executable, TEMPLATE, "0.1.0", out)

    assert (out / "Contents" / "MacOS" / "Roche").read_bytes() == b"\x00"
    assert not (out / "stale").exists()
    with (out / "Contents" / "Info.plist").open("rb") as f:
        assert plistlib.load(f)["CFBundleVersion"] == "0.1.0"


def test_finds_the_local_signing_identity() -> None:
    from bundle import has_identity

    listing = (
        '  1) 612459BD1631EA7DF75D3755BA2A75E6FB1CE9C0 "Roche Local Signing"'
        " (CSSMERR_TP_NOT_TRUSTED)\n     1 identities found\n"
    )
    assert has_identity(listing)
    assert not has_identity("     0 identities found\n")
    assert not has_identity('  1) ABC "Roche Local Signing Old"\n')
