"""PL-01/02/03. Linux checks the XcodeGen target; packaging checks the actual app."""
import copy
import os
from pathlib import Path
import plistlib
import re
import sys
from xml.parsers.expat import ExpatError

# V0.2 PRD §10 and V0.3 PRD §3. Payload checks use the standard library only.
USAGES = {
    "NSPhotoLibraryUsageDescription": (
        "用于查找截图、录屏、大视频、相似照片，以及可能模糊或过暗的照片，并把你确认过的项目移入「最近删除」。"
        "压缩或导出静态图时，会把新文件写回你的相册。不会上传照片。"
    ),
    "NSPhotoLibraryAddUsageDescription": "用于把你确认过的压缩视频或静态图保存到相册。不会上传照片。",
    "NSContactsUsageDescription": (
        "用于找出重复联系人，以及缺少姓名、电话和邮箱的联系人。"
        "只把你确认的字段写入你选定的联系人。不会删除联系人，也不会上传通讯录。"
    ),
    "NSCalendarsUsageDescription": "用于找出你可以清理的过期日程，并在你确认后删除。不会上传日历。",
    "NSCalendarsFullAccessUsageDescription": (
        "用于找出你可以清理的过期日程，并在你确认后删除。需要完全访问才能读取和删除。不会上传日历。"
    ),
}
FORBIDDEN = {
    "NSCalendarsWriteOnlyAccessUsageDescription",
    "NSRemindersUsageDescription",
    "NSRemindersFullAccessUsageDescription",
}
PREFIX = "INFOPLIST_KEY_"
CONFIGS = ("Debug", "Release")
LIMITED_ALERT = "PHPhotoLibraryPreventAutomaticLimitedAccessAlert"
INFO = "Config/Info.plist"
PRIVACY = "Config/PrivacyInfo.xcprivacy"
XCCONFIG = "Config/App.xcconfig"
LOCALIZED_INFO = {"infoplist.strings", "infoplist.stringsdict", "infoplist.xcstrings"}
PLIST_SETTINGS = {
    "INFOPLIST_FILE": INFO,
    "GENERATE_INFOPLIST_FILE": "YES",
    **{PREFIX + key: text for key, text in USAGES.items()},
}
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
        raise ValueError(f"PH-04 expected one read-only fileSize KVC call in {BRIDGE}, found {len(calls)} calls")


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
        [bridge, ("Other.m", '[r setValue:@1 forKey:@"fileSize"]')],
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


class UniqueDict(dict):
    """Neither YAML nor a plist may silently replace an earlier declaration."""

    def __setitem__(self, key, value):
        if key in self:
            raise ValueError("duplicate key")
        super().__setitem__(key, value)


def load_plist(path):
    try:
        with Path(path).open("rb") as stream:
            return plistlib.load(stream, dict_type=UniqueDict)
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError):
        raise ValueError("unreadable plist or duplicate key") from None


def check_usage(key, value, expected):
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"missing or empty {key}")
    if value != expected:
        raise ValueError(f"{key} differs from the PRD")


def usage_name(key):
    # Include conditional Xcode settings and platform/device variants of plist keys.
    name = key.strip().removeprefix(PREFIX)
    return re.split(r"[\[~-]", name, maxsplit=1)[0].strip()


def check_usage_keys(info, *, payload):
    for key in info:
        name = usage_name(key)
        if name in FORBIDDEN:
            raise ValueError(f"forbidden {name}")
        if name in USAGES and (not payload or name != key):
            raise ValueError(f"unexpected plist override for {name}")


def check_plist(info, *, payload):
    if not isinstance(info, dict):
        raise ValueError("expected Info.plist dictionary")
    check_usage_keys(info, payload=payload)
    if payload:
        for usage, expected in USAGES.items():
            check_usage(usage, info.get(usage), expected)
    if info.get(LIMITED_ALERT) is not True:
        raise ValueError(f"expected {LIMITED_ALERT} to be true")


def check_privacy(manifest):
    # Check the two required-reason declarations shipped by the default app.
    if not isinstance(manifest, dict):
        raise ValueError("expected PrivacyInfo.xcprivacy dictionary")
    if manifest.get("NSPrivacyTracking") is not False or manifest.get("NSPrivacyCollectedDataTypes") != []:
        raise ValueError("unexpected PrivacyInfo.xcprivacy tracking or data collection")
    reasons = {
        "NSPrivacyAccessedAPICategoryFileTimestamp": "3B52.1",
        "NSPrivacyAccessedAPICategoryDiskSpace": "85F4.1",
    }
    entries = manifest.get("NSPrivacyAccessedAPITypes")
    if not isinstance(entries, list):
        raise ValueError("invalid PrivacyInfo.xcprivacy API list")
    for entry in entries:
        if not isinstance(entry, dict) or not isinstance(entry.get("NSPrivacyAccessedAPIType"), str):
            raise ValueError("invalid PrivacyInfo.xcprivacy API category")
        category = entry["NSPrivacyAccessedAPIType"]
        codes = entry.get("NSPrivacyAccessedAPITypeReasons")
        if not isinstance(codes, list) or not codes or not all(isinstance(c, str) and c.strip() for c in codes):
            raise ValueError("invalid PrivacyInfo.xcprivacy API reasons")
        if reasons.get(category) in codes:
            del reasons[category]
    if reasons:
        raise ValueError("missing required PrivacyInfo.xcprivacy API reasons")


def check_setting(key, value, *, xcconfig=False):
    name = usage_name(key)
    if name in FORBIDDEN:
        raise ValueError(f"forbidden {name}")
    setting = key.partition("[")[0].strip()
    if name in USAGES and key != PREFIX + name:
        raise ValueError(f"unexpected override for {PREFIX + name}")
    if setting in {"INFOPLIST_PREPROCESS", "INFOPLIST_PREFIX_HEADER", "INFOPLIST_OTHER_PREPROCESSOR_FLAGS"}:
        raise ValueError("unexpected plist preprocessing")
    if setting not in PLIST_SETTINGS:
        return
    if xcconfig or key != setting:
        raise ValueError(f"unexpected override for {setting}")
    if setting == "GENERATE_INFOPLIST_FILE" and value is True:
        return  # PyYAML parses unquoted YES as a boolean.
    if name in USAGES:
        check_usage(setting, value, USAGES[name])
    elif value != PLIST_SETTINGS[setting]:
        raise ValueError(f"missing or incorrect {setting}")


def check_settings(node):
    # Check every branch before merging. A later valid value must not hide a
    # forbidden key or an invalid Debug, Release, partial or SDK override.
    if isinstance(node, list):
        for item in node:
            check_settings(item)
    elif isinstance(node, dict):
        for key, value in node.items():
            if key == "configFiles" and value != {config: XCCONFIG for config in CONFIGS}:
                raise ValueError("unexpected external xcconfig")
            if key == "info":
                raise ValueError("unexpected XcodeGen info override")
            check_setting(key, value)
            check_settings(value)


def xcconfig_lines(text):
    for line in re.sub(r"\\\r?\n", "", text).splitlines():
        line = line.partition("//")[0].strip()
        if line:
            yield line


def check_xcconfig(text, *, allow_local=False):
    # Only the documented optional local overrides may include another file.
    for line in xcconfig_lines(text):
        if allow_local and line == '#include? "App.local.xcconfig"':
            local = Path("Config/App.local.xcconfig")
            if local.exists():
                check_xcconfig(local.read_text(encoding="utf-8-sig"))
            continue
        assignment = re.fullmatch(r"(\w+)(?:\s*\[[^]]+\])*\s*[+?]?=.*", line)
        if not assignment:
            raise ValueError("unsupported xcconfig directive")
        check_setting(assignment[1], None, xcconfig=True)


def check_resources(app):
    if {"path": PRIVACY, "buildPhase": "resources"} not in app["sources"]:
        raise ValueError("missing PrivacyInfo.xcprivacy resource")
    check_privacy(load_plist(PRIVACY))
    # Inspect other plist resources copied by XcodeGen. Localized InfoPlist
    # tables can replace a prompt even when the main Info.plist is correct.
    root = Path.cwd().resolve()
    for source in app["sources"]:
        path = Path(source["path"] if isinstance(source, dict) else source)
        if not path.resolve().is_relative_to(root):
            raise ValueError("unexpected external source")
        for item in path.rglob("*") if path.is_dir() else (path,):
            if item.name.casefold() in LOCALIZED_INFO:
                raise ValueError("unexpected localized InfoPlist override")
            if item.suffix.casefold() == ".plist":
                if not item.resolve().is_relative_to(root):
                    raise ValueError("unexpected external plist")
                data = load_plist(item)
                if isinstance(data, dict):
                    check_usage_keys(data, payload=False)


def check_project(spec):
    app = spec["targets"]["iPhoneCleaner"]
    if app["type"] != "application" or app["platform"] != "iOS":
        raise ValueError("expected iOS application")
    if "include" in spec or "configFiles" not in app:
        raise ValueError("expected self-contained project with Debug and Release xcconfig")
    base = app["settings"]["base"]
    for key in PLIST_SETTINGS:
        check_setting(key, base.get(key))
    check_settings(spec)
    if not Path(base["SWIFT_OBJC_BRIDGING_HEADER"]).is_file():
        raise ValueError("missing Photos bridge")
    check_xcconfig(Path(XCCONFIG).read_text(encoding="utf-8-sig"), allow_local=True)
    check_plist(load_plist(INFO), payload=False)
    check_resources(app)


def expect_rejection(check, key, *args, **kwargs):
    try:
        check(*args, **kwargs)
    except ValueError as error:
        if key not in str(error):
            raise
        return 1
    raise RuntimeError(f"invalid {key} accepted")


def test_usages(spec):
    info = {**USAGES, LIMITED_ALERT: True}
    check_plist(info, payload=True)
    check_plist({LIMITED_ALERT: True}, payload=False)
    check_xcconfig("PRODUCT_BUNDLE_IDENTIFIER = example.test")
    project = copy.deepcopy(spec)
    settings = project["targets"]["iPhoneCleaner"]["settings"]
    settings["configs"] = {"Debug": {PREFIX + k: v for k, v in USAGES.items()}}
    check_project(project)

    project_cases = plist_cases = config_cases = 0
    for usage, expected in USAGES.items():
        key = PREFIX + usage
        invalid = (None, "", " \t\n　", False, 0, "$(UNDEFINED)", "${UNDEFINED}", "wrong description", expected + " ")
        for config in (None, *CONFIGS, "debug", "rel"):
            for value in invalid:
                bad = copy.deepcopy(spec)
                settings = bad["targets"]["iPhoneCleaner"]["settings"]
                if config:
                    settings["configs"] = {config: {"base": {key: value}}}
                else:
                    settings["base"][key] = value
                project_cases += expect_rejection(check_project, key, bad)
        bad = copy.deepcopy(spec)
        del bad["targets"]["iPhoneCleaner"]["settings"]["base"][key]
        project_cases += expect_rejection(check_project, key, bad)
        for value in invalid:
            plist_cases += expect_rejection(check_plist, usage, {**info, usage: value}, payload=True)
        missing = info.copy()
        del missing[usage]
        plist_cases += expect_rejection(check_plist, usage, missing, payload=True)
        plist_cases += expect_rejection(check_plist, usage, {usage: expected, LIMITED_ALERT: True}, payload=False)
        plist_cases += expect_rejection(check_plist, usage, {**info, usage + "~iphone": ""}, payload=True)
        config_cases += expect_rejection(check_xcconfig, key, key + "[sdk=iphoneos*] = ")

    for key in PLIST_SETTINGS:
        for scope in ("project", "target"):
            bad = copy.deepcopy(spec)
            owner = bad if scope == "project" else bad["targets"]["iPhoneCleaner"]
            owner.setdefault("settings", {})["configs"] = {"Release": {key + "[sdk=iphoneos*]": ""}}
            project_cases += expect_rejection(check_project, key, bad)
    for usage in FORBIDDEN:
        key = PREFIX + usage
        for setting in (key, key + "[sdk=iphoneos*]"):
            for value in (None, "", "forbidden"):
                for config in (None, *CONFIGS):
                    bad = copy.deepcopy(spec)
                    settings = bad["targets"]["iPhoneCleaner"]["settings"]
                    if config:
                        settings["configs"] = {config: {setting: value}}
                    else:
                        settings["base"][setting] = value
                    project_cases += expect_rejection(check_project, usage, bad)
            config_cases += expect_rejection(check_xcconfig, usage, setting + " = ")
        for payload in (False, True):
            base = info if payload else {LIMITED_ALERT: True}
            for alias in (usage, usage + "~iphone", key):
                for value in ("", "forbidden"):
                    plist_cases += expect_rejection(check_plist, usage, {**base, alias: value}, payload=payload)
    # Keep a regression fixture independent of FORBIDDEN. Removing the old
    # Reminders key must not silently remove the negative tests along with it.
    legacy = "NSRemindersUsageDescription"
    conditional = PREFIX + legacy + "[sdk=iphoneos*]"
    bad = copy.deepcopy(spec)
    bad.setdefault("settings", {})["configs"] = {"Release": {conditional: "forbidden"}}
    project_cases += expect_rejection(check_project, legacy, bad)
    config_cases += expect_rejection(check_xcconfig, legacy, conditional + " = forbidden")
    for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
        payload = plistlib.dumps({**info, legacy: "forbidden"}, fmt=fmt)
        plist_cases += expect_rejection(check_plist, legacy, plistlib.loads(payload), payload=True)
    for payload in (False, True):
        base = USAGES if payload else {}
        for value in (None, False, 1, "YES"):
            plist_cases += expect_rejection(check_plist, LIMITED_ALERT, {**base, LIMITED_ALERT: value}, payload=payload)
    print(f"U-02 negatives passed: {project_cases} project, {config_cases} xcconfig, {plist_cases} plist "
          "(missing, empty, whitespace, type, placeholder, wrong text, configuration, SDK and forbidden keys)")


def read_project(path="project.yml"):
    import yaml

    class ProjectLoader(yaml.SafeLoader):
        def construct_mapping(self, node, deep=False):
            result = UniqueDict()
            for k, v in self.construct_pairs(node, deep=deep):
                result[k] = v
            return result

    try:
        return yaml.load(Path(path).read_text(encoding="utf-8"), Loader=ProjectLoader)
    except yaml.YAMLError:
        raise ValueError(f"invalid {path}") from None


def main():
    if len(sys.argv) in (2, 3):
        check_plist(load_plist(sys.argv[1]), payload=True)
        if len(sys.argv) == 3:
            check_privacy(load_plist(sys.argv[2]))
            print("Payload PrivacyInfo.xcprivacy checks passed")
        source = "Payload Info.plist"
    elif len(sys.argv) == 1:
        spec = read_project()
        check_project(spec)
        check_size_kvc(repository_sources())
        test_size_kvc()
        test_usages(spec)
        source = "iPhoneCleaner Debug + Release"
    else:
        sys.exit("usage: verify-photos.py [Info.plist [PrivacyInfo.xcprivacy]]")
    print(f"{source}: {', '.join(USAGES)} match V0.2 PRD §10 and V0.3 PRD §3. "
          f"Absent: {', '.join(sorted(FORBIDDEN))}. Limited access alert check passed.")


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"PL-01/02/03: {error}")
