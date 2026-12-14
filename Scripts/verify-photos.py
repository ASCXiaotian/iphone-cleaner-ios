"""PL-01/02/03. Linux checks the XcodeGen target; packaging checks the actual app."""
import copy
import os
from pathlib import Path
import plistlib
import re
import sys

USAGE = "NSPhotoLibraryUsageDescription"
KEY = "INFOPLIST_KEY_" + USAGE
BRIDGE = "App/PhotoBridge.m"

# Match literal KVC calls, including split lines, without banning ordinary fileSize properties.
KVC = re.compile(
    r'(?:\bvalue\s*\(\s*forKey(?:Path)?|\bvalueForKey(?:Path)?|'
    r'\bsetValue\b[^;{}]*?\bforKey(?:Path)?)\s*:\s*@?#*"fileSize"#*'
)
COMMENTS = re.compile(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/', re.S)


def check_size_kvc(sources):
    calls = []
    for path, source in sources:
        code = COMMENTS.sub(lambda match: match[1] or " ", source)
        calls.extend((path, match[0]) for match in KVC.finditer(code))
    if calls != [(BRIDGE, 'valueForKey:@"fileSize"')]:
        raise ValueError(f"PH-04 expected one read-only fileSize KVC call in {BRIDGE}, found {calls}")


def repository_sources():
    for root, dirs, names in os.walk("."):
        dirs[:] = [d for d in dirs if d not in {".git", ".build", ".swiftpm", "DerivedData"}]
        for name in names:
            path = Path(root, name)
            if path.suffix.lower() in {".swift", ".m", ".mm", ".h", ".hpp", ".pch", ".c", ".cc", ".cpp"}:
                yield path.as_posix(), path.read_text(encoding="utf-8")


def test_size_kvc():
    bridge = (BRIDGE, '[resource valueForKey:@"fileSize"]')
    check_size_kvc([bridge, ("Other.swift", 'let n = item.fileSize // value(forKey: "fileSize")'),
                    ("Other.m", '/* [r valueForKey:@"fileSize"] */ id n = item.fileSize;')])
    negatives = [
        [], [bridge, bridge], [("Other.m", bridge[1])],
        [bridge, ("Other.m", '[r valueForKey: @"fileSize"]')],
        [bridge, ("Other.mm", '[r valueForKeyPath:@"fileSize"]')],
        [bridge, ("Other.swift", 'resource.value(forKey: "fileSize")')],
        [bridge, ("Other.swift", 'resource.value( /* key */ forKeyPath:\n #"fileSize"#)')],
        [bridge, ("Other.swift", 'resource.setValue(1, forKey: "fileSize")')],
    ]
    for sources in negatives:
        try:
            check_size_kvc(sources)
        except ValueError:
            continue
        raise RuntimeError(f"invalid fileSize KVC accepted: {sources}")
    print(f"PH-04 fileSize KVC: one read in {BRIDGE}; property/comment positives and "
          f"{len(negatives)} negatives passed (missing, duplicate, relocated, ObjC, Swift, write)")


def require_usage(value):
    if not isinstance(value, str) or not value.strip() or "$(" in value:
        raise ValueError(f"missing or empty {USAGE}")


def check_target(target):
    settings = target["settings"]
    base = settings["base"]
    require_usage(base.get(KEY))
    if target["type"] != "application" or target["platform"] != "iOS":
        raise ValueError("expected iOS application")
    for name in ("Debug", "Release"):
        effective = {**base, **settings.get("configs", {}).get(name, {})}
        require_usage(effective.get(KEY))
        if effective["GENERATE_INFOPLIST_FILE"] not in (True, "YES"):
            raise ValueError("generated Info.plist disabled")
        with Path(effective["INFOPLIST_FILE"]).open("rb") as source:
            info = plistlib.load(source)
            if USAGE in info or info.get("PHPhotoLibraryPreventAutomaticLimitedAccessAlert") is not True:
                raise ValueError("unexpected plist override or missing limited access flag")
        if not Path(effective["SWIFT_OBJC_BRIDGING_HEADER"]).is_file():
            raise ValueError("missing Photos bridge")


if len(sys.argv) == 2:
    with Path(sys.argv[1]).open("rb") as payload:
        plist = plistlib.load(payload)
    require_usage(plist.get(USAGE))
    if plist.get("PHPhotoLibraryPreventAutomaticLimitedAccessAlert") is not True:
        raise ValueError("limited access flag missing from Payload")
    print("Payload Info.plist PhotoKit checks passed")
else:
    import yaml

    spec = yaml.safe_load(Path("project.yml").read_text(encoding="utf-8"))
    app = spec["targets"]["iPhoneCleaner"]
    check_target(app)
    check_size_kvc(repository_sources())
    test_size_kvc()
    for value in (None, "", " \t\n　", False, 0, "$(UNDEFINED)"):
        for config in (None, "Release"):
            bad = copy.deepcopy(app)
            settings = bad["settings"]
            if config:
                settings.setdefault("configs", {})[config] = {KEY: value}
            elif value is None:
                del settings["base"][KEY]
            else:
                settings["base"][KEY] = value
            try:
                check_target(bad)
            except ValueError:
                continue
            raise RuntimeError("invalid usage string accepted")
    print(f"iPhoneCleaner Debug + Release {KEY} nonempty; missing, empty, whitespace and override negatives passed")
