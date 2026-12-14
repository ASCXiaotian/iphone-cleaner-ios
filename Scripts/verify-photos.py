"""PL-01/02/03. Linux checks the XcodeGen target; packaging checks the actual app."""
import copy
import os
from pathlib import Path
import plistlib
import re
import sys

# V0.2 PRD §10. The Payload check must work without PyYAML or a generated project.
USAGES = {
    "NSPhotoLibraryUsageDescription": (
        "用于查找截图、录屏、大视频、相似照片，以及可能模糊或过暗的照片，并把你确认过的项目移入「最近删除」。"
        "压缩或导出静态图时，会把新文件写回你的相册。不会上传照片。"
    ),
    "NSPhotoLibraryAddUsageDescription": "用于把你确认过的压缩视频或静态图保存到相册。不会上传照片。",
}
PREFIX = "INFOPLIST_KEY_"
CONFIGS = ("Debug", "Release")
PLIST_SETTINGS = {"GENERATE_INFOPLIST_FILE", "INFOPLIST_FILE"} | {PREFIX + key for key in USAGES}
LIMITED_ALERT = "PHPhotoLibraryPreventAutomaticLimitedAccessAlert"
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


def require_usages(values, source, prefix=""):
    for usage, expected in USAGES.items():
        key = prefix + usage
        value = values.get(key)
        if not isinstance(value, str) or not value.strip():
            raise ValueError(f"{source}: missing or empty {key}")
        if value != expected:
            raise ValueError(f"{source}: {key} does not match V0.2 PRD §10")


def check_plist(info, *, payload):
    if payload:
        require_usages(info, "Payload")
    else:
        # The source plist must not shadow the generated INFOPLIST_KEY_* settings.
        for usage in USAGES:
            if usage in info:
                raise ValueError(f"unexpected source plist override for {usage}")
    if info.get(LIMITED_ALERT) is not True:
        raise ValueError(f"expected {LIMITED_ALERT} to be true")


def settings_for_config(settings, name):
    # XcodeGen also matches selectors such as "debug" and "rel" to Debug and Release.
    effective = settings.get("base", settings).copy()
    for selector, overrides in settings.get("configs", {}).items():
        if selector.casefold() in name.casefold():
            effective.update(settings_for_config(overrides, name))
    return effective


def check_target(target):
    settings = target["settings"]
    require_usages(settings["base"], "base", PREFIX)
    if target["type"] != "application" or target["platform"] != "iOS":
        raise ValueError("expected iOS application")
    for name in CONFIGS:
        effective = settings_for_config(settings, name)
        require_usages(effective, name, PREFIX)
        for key in effective:
            if "[" in key and key.partition("[")[0] in PLIST_SETTINGS:
                raise ValueError(f"{name}: unexpected conditional override for {key}")
        generate = effective.get("GENERATE_INFOPLIST_FILE")
        if generate is not True and generate != "YES":
            raise ValueError(f"{name}: generated Info.plist disabled")
        with Path(effective["INFOPLIST_FILE"]).open("rb") as source:
            check_plist(plistlib.load(source), payload=False)
        if not Path(effective["SWIFT_OBJC_BRIDGING_HEADER"]).is_file():
            raise ValueError("missing Photos bridge")


def expect_rejection(app, key):
    try:
        check_target(app)
    except ValueError as error:
        if key not in str(error):
            raise
        return
    raise RuntimeError(f"invalid {key} accepted")


def test_usages(app):
    negatives = 0
    for usage in USAGES:
        key = PREFIX + usage
        for config in (None, *CONFIGS):
            for value in (None, "", " \t\n　", False, 0, "$(UNDEFINED)", "${UNDEFINED}", "wrong description"):
                bad = copy.deepcopy(app)
                settings = bad["settings"]
                if config:
                    settings["configs"] = {config: {key: value}}
                elif value is None:
                    del settings["base"][key]
                else:
                    settings["base"][key] = value
                expect_rejection(bad, key)
                negatives += 1
        for selector in ("debug", "rel"):
            bad = copy.deepcopy(app)
            bad["settings"]["configs"] = {selector: {"base": {key: ""}}}
            expect_rejection(bad, key)
            negatives += 1
    for key in PLIST_SETTINGS:
        bad = copy.deepcopy(app)
        bad["settings"]["base"][key + "[sdk=iphoneos*]"] = ""
        expect_rejection(bad, key)
        negatives += 1
    print(f"iPhoneCleaner Debug + Release: {', '.join(PREFIX + key for key in USAGES)} "
          f"nonempty and match V0.2 PRD §10. {negatives} negatives passed "
          "(missing, empty, whitespace, type, placeholder, wrong text, configuration and SDK overrides)")


if len(sys.argv) == 2:
    with Path(sys.argv[1]).open("rb") as payload:
        plist = plistlib.load(payload)
    check_plist(plist, payload=True)
    for key in USAGES:
        print(f"Payload Info.plist {key} = {plist[key]}")
    print("Payload Info.plist PhotoKit checks passed")
elif len(sys.argv) == 1:
    import yaml

    spec = yaml.safe_load(Path("project.yml").read_text(encoding="utf-8"))
    app = spec["targets"]["iPhoneCleaner"]
    check_target(app)
    check_size_kvc(repository_sources())
    test_size_kvc()
    test_usages(app)
else:
    sys.exit("usage: verify-photos.py [Payload/iPhoneCleaner.app/Info.plist]")
