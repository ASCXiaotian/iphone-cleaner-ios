"""PL-01/02/03. Linux checks the XcodeGen target; packaging checks the actual app."""
import copy
from pathlib import Path
import plistlib
import sys

USAGE = "NSPhotoLibraryUsageDescription"
KEY = "INFOPLIST_KEY_" + USAGE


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
