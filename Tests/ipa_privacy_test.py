"""Exercise privacy checks on synthetic user names, metadata and staged packages."""
from pathlib import Path
import tempfile
import zipfile
from unittest.mock import patch

from ipa_privacy import audit, verify, contains_login


def rejected(operation, reason):
    try:
        operation()
    except ValueError as exc:
        assert reason in str(exc), str(exc)
    else:
        raise AssertionError(reason)


with patch("ipa_privacy.getpass.getuser", return_value="zx"):
    for raw in (b"zx", b'{"user":"ZX"}', b"owner=zx\n", b"Payload/test-zx.png",
                b"/Users/zx/Library", b"\0zx\0", "用户为zx。".encode(),
                "name: ZX".encode("utf-16le"), b"\xff\x00creator: zx\x00\xfb"):
        rejected(lambda: audit(raw, 1), "build machine login")
    for raw in (b"abzxcd", b"\xff\xabzx\xfc", b"Data/azx.png", b"ozx100"):
        audit(raw, 2)
    assert contains_login(b"ablongusernamecd", b"longusername")
    for raw, reason in [(b"/Users/other/Developer", "local path"), (b"DerivedData/a", "local path"),
                        ("C:\\Users\\other".encode("utf-16le"), "local path"),
                        (b"token=" + b"a"*12, "embedded login"),
                        (b"Bearer " + b"t"*20, "credentials"),
                        (b"offline-fixture", "test content"), (b"@example.org", "possible personal data")]:
        rejected(lambda: audit(raw, 3), reason)
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)
        rejected(lambda: verify(path / "test-zx.ipa"), "build machine login")
        ipa = path / "sample.ipa"
        for name, reason in [("Payload/a.app/zx.zip", "unexpected resource"),
                             ("Payload/a.app/zx.png", "build machine login"),
                             ("Payload/a.app/_CodeSignature/CodeResources", "unexpected resource"),
                             ("Payload/a.app/a.mobileprovision", "unexpected resource"),
                             ("Payload/../outside", "unexpected resource")]:
            with zipfile.ZipFile(ipa, "w") as package:
                package.writestr(name, b"")
            rejected(lambda: verify(ipa), reason)
print("PASS short login boundaries, UTF-16, paths, credentials, identifiers, archive paths and signing data")
