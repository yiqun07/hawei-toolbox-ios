"""Check an unsigned iOS distribution package offline. Only strip a disposable Payload copy."""
import argparse
import getpass
import hashlib
from pathlib import Path, PurePosixPath
import plistlib
import re
import stat
import struct
import subprocess
import zipfile

# Do not print a matched value or account name in a log.
RULES = {
    "local path": rb"/(?:Users|private/(?:var|tmp)|var/(?:mobile|folders)|home|Volumes|tmp)/|[A-Za-z]:\\Users\\|DerivedData/|\.build/Objects-normal/",
    "credentials": rb"-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED )?PRIVATE KEY|(?:github_pat_|gh[pousr]_|sk-)[A-Za-z0-9_-]{20,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.|AKIA[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{35}|Bearer [A-Za-z0-9._~-]{12,}",
    "embedded login": rb"""(?:[?&]|["']|\b)(?:auth_token|token|access_token|password|sessionid|cookie|api_key|client_secret|admin_token)["']?\s*(?:[:=]\s*["']|=\s*|:\s*(?![a-z_$][a-z0-9_$]*\.createToken\b))[a-z0-9+_./=-]{8,}""",
    "possible personal data": rb"(?<![0-9])(?:1[3-9][0-9]{9}|20[12][0-9]{7}|[1-9][0-9]{5}(?:19|20)[0-9]{9}[0-9x])(?=$|[^0-9])|@[a-z0-9.-]+\.(?:com|cn|net|org|edu)\b",
    "test content": rb"LocalQA[0-9]+|offline-fixture|sample-[ab]\x00|XCTestBundlePath|example-input",
}
BLOCKED = re.compile(r"(?i)(?:^|/)(?:__MACOSX|\.git|\.env|Tests|_CodeSignature|\.DS_Store)(?:/|$)|\.(?:p12|pem|p8|key|mobileprovision|dSYM|swift|py|cer|log|sqlite|sqlite3|db|xcarchive|xctest|debug\.dylib|zip|ipa)$")
PATTERNS = {key: re.compile(pattern, re.I if key == "embedded login" else 0) for key, pattern in RULES.items()}


def contains_login(data, login):
    # Short names occur by chance in compressed images and machine instructions.
    # Match them as complete tokens in paths, delimited metadata and text. Retain
    # the original substring test for longer names, and scan paths separately.
    if not login:
        raise ValueError("Missing local login for privacy checks")
    if len(login) >= 5:
        return login.lower() in data.lower()
    if login.lower() not in data.lower():
        return False
    escaped = re.escape(login)
    if re.search(rb"(?i)(?:^|[\x00\s/\\.:=,;'\"<>\[\]()@_-])" + escaped
                 + rb"(?=$|[\x00\s/\\.:=,;'\"<>\[\]()@_-])", data):
        return True
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return False
    return re.search(r"(?<![A-Za-z0-9])" + re.escape(login.decode()) +
                     r"(?![A-Za-z0-9])", text, re.I) is not None


def audit(data, index):
    # Examine UTF-8 and ASCII text stored as UTF-16 in assets or binary property lists.
    for part in [data, data.replace(b"\0", b"")] if b"\0" in data else [data]:
        if contains_login(part, getpass.getuser().encode()):
            raise ValueError(f"Entry {index}: build machine login")
        for name, pattern in PATTERNS.items():
            if pattern.search(part):
                raise ValueError(f"Entry {index}: review {name}")


def fingerprint(data):
    if data[:4] != b"\xcf\xfa\xed\xfe":
        raise ValueError("Expected a thin 64-bit iOS executable")
    offset = 32
    sections = {}
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        kind, size = struct.unpack_from("<II", data, offset)
        if kind == 0x1B:
            sections["uuid"] = data[offset + 8:offset + 24]
        if kind == 0x80000028:
            sections["entry"] = data[offset + 8:offset + 24]
        if kind == 0x19:
            for i in range(struct.unpack_from("<I", data, offset + 64)[0]):
                pos = offset + 72 + i * 80
                length, start = struct.unpack_from("<QI", data, pos + 40)
                if start and length:
                    sections[data[pos:pos + 32]] = hashlib.sha256(data[start:start + length]).digest()
        offset += size
    if not {"entry", "uuid"} <= sections.keys() or len(sections) < 3:
        raise ValueError("Missing Mach-O entry or UUID")
    return sections


def strip_stage(payload):
    if payload.name != "Payload" or payload.is_symlink():
        raise ValueError("Only a temporary unsigned Payload directory can be processed")
    bundles = [*payload.glob("*.app"), *payload.rglob("*.appex")]
    if not bundles or any(f.is_symlink() or BLOCKED.search(f.relative_to(payload).as_posix()) for f in payload.rglob("*")):
        raise ValueError("Unexpected files, links or signing data in staging directory")
    for bundle in bundles:
        name = plistlib.loads((bundle / "Info.plist").read_bytes())["CFBundleExecutable"]
        if Path(name).name != name:
            raise ValueError("Invalid executable name")
        file = bundle / name
        if file.stat().st_nlink != 1:
            raise ValueError("Staged executable is not an independent copy")
        before = fingerprint(file.read_bytes())
        subprocess.run(["xcrun", "strip", "-S", str(file)], check=True)
        if before != fingerprint(file.read_bytes()):
            raise ValueError("Executable content changed")
        print("PASS strip", bundle.suffix, len(before) - 2, "sections, entry and UUID")


def verify(ipa):
    audit(ipa.name.encode(), "archive")
    with zipfile.ZipFile(ipa) as package:
        names = package.namelist()
        if package.testzip() is not None or not names or len(names) != len(set(names)):
            raise ValueError("Corrupt archive or duplicate file")
        checked = 0
        for index, info in enumerate(package.infolist()):
            path = info.filename
            if (not path.startswith("Payload/") or ".." in PurePosixPath(path).parts
                    or stat.S_ISLNK(info.external_attr >> 16) or BLOCKED.search(path)):
                raise ValueError(f"Entry {index}: unexpected resource or signing data")
            audit(path.encode(), index)
            data = package.read(info)
            audit(data, index)
            if path.endswith((".app/Info.plist", ".appex/Info.plist")):
                exe = plistlib.loads(data)["CFBundleExecutable"]
                fingerprint(package.read(str(PurePosixPath(path).parent / exe)))
                checked += 1
        if checked != 1 + sum(n.endswith(".appex/Info.plist") for n in names):
            raise ValueError("Invalid app bundle structure")
        print("PASS", len(names), "entries,", checked, "executables checked")
    print("SHA-256", hashlib.sha256(ipa.read_bytes()).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("target", type=Path)
    parser.add_argument("--strip-stage", action="store_true", help="strip a staged Payload copy before signing")
    args = parser.parse_args()
    (strip_stage if args.strip_stage else verify)(args.target)
