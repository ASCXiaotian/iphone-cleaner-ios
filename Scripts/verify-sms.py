"""SG-01/03/04, PL-01/03/04. With no arguments check XcodeGen and run Linux fixtures."""
from importlib import import_module
import os
from pathlib import Path
import re
import stat
import sys
import unicodedata
import zipfile

# Reuse the standalone checker without writing generated files into Scripts/.
sys.dont_write_bytecode = True
photos = import_module("verify-photos")

APP = "iPhoneCleaner"
SMS = "SMSFilter"
MAIN = f"Payload/{APP}.app"
PLUGINS = MAIN + "/PlugIns"
EXT = PLUGINS + f"/{SMS}.appex"
GROUP = "SMSAppGroupIdentifier"
SMS_INFO = "Config/SMSFilter.plist"
POINT = "com.apple.identitylookup.message-filter"
PRINCIPAL = ".MessageFilterExtension"
# Match SMSChannel.validIdentifier in the app and extension.
IDENTIFIER = re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
NETWORK = re.compile(
    r"\b(?:deferQueryRequestToNetwork|ILMessageFilterExtensionNetworkURL|"
    r"(?:NS)?URLSession\w*|(?:NS)?URLRequest|NSURLConnection|CFNetwork|"
    r"Network|NetworkExtension|NWConnection\w*|NWListener|NWPathMonitor|"
    r"getaddrinfo|socket)\b|(?:https?|wss?)://", re.I
)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_group(value):
    require(isinstance(value, str) and (value == "" or (
        value.startswith("group.") and IDENTIFIER.fullmatch(value)
    )), f"invalid {GROUP}")


def check_offline(value):
    if isinstance(value, dict):
        for key, item in value.items():
            require("networkurl" not in key.casefold(), "forbidden network URL key")
            check_offline(item)
    elif isinstance(value, list):
        for item in value:
            check_offline(item)
    elif isinstance(value, str):
        require(not re.search(r"(?:https?|wss?)://", value, re.I), "forbidden network URL")


def check_info(info, *, extension, payload):
    require(isinstance(info, dict), "expected Info.plist dictionary")
    protected = {GROUP, "NSExtension", "CFBundleExecutable", "CFBundleIdentifier",
                 "CFBundlePackageType", photos.LIMITED_ALERT}
    for key in info:
        name = photos.usage_name(key)
        require(name not in protected or key == name, f"unexpected override for {name}")
    check_offline(info)
    if payload:
        check_group(info.get(GROUP))
    else:
        require(info.get(GROUP) == "$(SMS_APP_GROUP)", f"expected shared {GROUP} setting")

    if extension:
        photos.check_usage_keys(info, payload=False)
        if not payload:
            require(info.get("CFBundleIdentifier") == "$(PRODUCT_BUNDLE_IDENTIFIER)"
                    and info.get("CFBundleExecutable") == "$(EXECUTABLE_NAME)"
                    and info.get("CFBundlePackageType") == "XPC!", "incorrect extension plist settings")
        module = SMS if payload else "$(PRODUCT_MODULE_NAME)"
        require(info.get("NSExtension") == {
            "NSExtensionPointIdentifier": POINT,
            "NSExtensionPrincipalClass": module + PRINCIPAL,
        }, "unexpected NSExtension point, principal class or attributes")
    else:
        require("NSExtension" not in info, "unexpected NSExtension in app")
        if not payload:
            require(not {"CFBundleIdentifier", "CFBundleExecutable", "CFBundlePackageType"} & info.keys(),
                    "unexpected app plist override")
        photos.check_plist(info, payload=payload)


def check_bundle(tree, bundle, product):
    extension = product == SMS
    require(bundle + "/Info.plist" in tree and bundle + "/" + product in tree,
            f"missing Info.plist or executable in {product}")
    info = photos.load_plist(tree[bundle + "/Info.plist"])
    check_info(info, extension=extension, payload=True)
    expected_type = "XPC!" if extension else "APPL"
    require(info.get("CFBundlePackageType") == expected_type, "wrong bundle type")
    identifier = info.get("CFBundleIdentifier")
    require(isinstance(identifier, str) and IDENTIFIER.fullmatch(identifier), "invalid CFBundleIdentifier")
    require(info.get("CFBundleExecutable") == product, "unexpected CFBundleExecutable")
    binary = tree[bundle + "/" + product]
    require(binary.is_file() and binary.stat().st_size and os.access(binary, os.X_OK),
            f"missing, empty or non-executable {product}")
    return info


def safe_path(name):
    require(not re.search(r"[\\:\x00-\x1f\x7f]", name) and
            all(part and not part.endswith((" ", ".")) for part in name.split("/")),
            "unsafe path")


def staged_tree(payload, sms):
    """Index exact names, including empty directories. Never descend through links."""
    tree = {}
    folded = set()

    def visit(path, name):
        safe_path(name)
        alias = unicodedata.normalize("NFC", name).casefold()
        require(alias not in folded, "ambiguous staged path")
        folded.add(alias)
        require(not path.is_symlink() and (path.is_dir() or path.is_file()), "invalid staged file")
        tree[name] = path
        leaf = path.name.casefold()
        if leaf == "plugins" or leaf.endswith((".appex", ".app", ".xpc")):
            require(name == MAIN or (sms and name in (PLUGINS, EXT)), "unexpected app or extension")
        require(leaf not in photos.LOCALIZED_INFO, "localized InfoPlist override")
        if path.is_dir():
            for child in path.iterdir():
                visit(child, name + "/" + child.name)
        elif leaf == "info.plist" and name not in (MAIN + "/Info.plist", EXT + "/Info.plist"):
            info = photos.load_plist(path)
            require(isinstance(info, dict) and not any(
                photos.usage_name(key) == "NSExtension"
                or (photos.usage_name(key) == "CFBundlePackageType" and value == "XPC!")
                for key, value in info.items()
            ), "unexpected embedded extension")

    visit(payload, "Payload")
    require({name for name in tree if name.count("/") == 1} == {MAIN}, "expected only iPhoneCleaner.app")
    if sms:
        require({name for name in tree if name.rpartition("/")[0] == PLUGINS} == {EXT},
                "expected only PlugIns/SMSFilter.appex")
    return tree


def check_zip(tree, ipa):
    # Only accept entries that exactly name an already checked path. A ZIP may
    # omit explicit parent entries. Compare contents in bounded chunks, never extract.
    seen = set()
    represented = set()
    with zipfile.ZipFile(ipa) as archive:
        for entry in archive.infolist():
            name = entry.orig_filename.removesuffix("/")
            safe_path(name)
            require(entry.orig_filename == entry.filename and name not in seen, "ambiguous ZIP path")
            seen.add(name)
            require(name in tree, f"unexpected ZIP member {name}")
            path = tree[name]
            directory = path.is_dir()
            mode = entry.external_attr >> 16
            kind = stat.S_IFDIR if directory else stat.S_IFREG
            require(entry.is_dir() == directory and stat.S_IFMT(mode) in (0, kind), f"invalid ZIP type for {name}")
            require(entry.file_size == (0 if directory else path.stat().st_size), f"wrong ZIP size for {name}")
            with archive.open(entry) as member:
                if not directory:
                    if name in (MAIN + "/" + APP, EXT + "/" + SMS):
                        require(mode & 0o111, "non-executable ZIP binary")
                    with path.open("rb") as staged:
                        while chunk := staged.read(1024 * 1024):
                            require(member.read(len(chunk)) == chunk, f"ZIP contents differ for {name}")
                require(not member.read(1), "extra ZIP data")
            while name and name not in represented:
                represented.add(name)
                name = name.rpartition("/")[0]
    require(represented == tree.keys(), "missing ZIP member")


def check_payload(mode, payload, ipa=None):
    sms = mode == "sms"
    tree = staged_tree(payload, sms)
    main = check_bundle(tree, MAIN, APP)
    require(MAIN + "/PrivacyInfo.xcprivacy" in tree, "missing PrivacyInfo.xcprivacy")
    photos.check_privacy(photos.load_plist(tree[MAIN + "/PrivacyInfo.xcprivacy"]))
    if sms:
        ext = check_bundle(tree, EXT, SMS)
        require(ext["CFBundleIdentifier"].startswith(main["CFBundleIdentifier"] + "."),
                "wrong extension CFBundleIdentifier prefix")
        require(main[GROUP] == ext[GROUP], f"inconsistent {GROUP}")
    if ipa is not None:
        check_zip(tree, ipa)


def check_specs(default, overlay):
    # Keep the optional spec additive. Do not simulate XcodeGen merges that
    # could mask a second target, source, group, signing or SDK override.
    core = [{"package": "CleanerCore", "product": "CleanerCore"}]
    app = default["targets"][APP]
    require(set(default) == {"name", "options", "packages", "targets", "schemes"}
            and set(default["targets"]) == {APP}
            and default["packages"] == {"CleanerCore": {"path": "Packages/CleanerCore"}}
            and set(app) == {"type", "platform", "sources", "dependencies", "configFiles", "settings"}
            and app["sources"] == [{"path": "App"}, {"path": photos.PRIVACY, "buildPhase": "resources"}]
            and app["dependencies"] == core, "expected standalone default target")
    require(set(app["settings"]) == {"base"}, "unexpected app settings override")
    base = app["settings"]["base"]
    require(base.get("PRODUCT_NAME") == APP, "unexpected app name")
    for key in base:
        name = photos.usage_name(key)
        require((name != "PRODUCT_NAME" or key == name)
                and name not in {"PRODUCT_BUNDLE_IDENTIFIER", "SMS_APP_GROUP", GROUP, "CODE_SIGN_ENTITLEMENTS",
                                 "CFBundleIdentifier", "CFBundleExecutable", "CFBundlePackageType", photos.LIMITED_ALERT}
                and not name.startswith(("NSExtension", "ILMessageFilter")), "unexpected app setting")

    require(set(overlay) == {"include", "targets"} and overlay["include"] == ["project.yml"]
            and set(overlay["targets"]) == {APP, SMS}, "unexpected SMS overlay")
    addition = overlay["targets"][APP]
    require(addition == {"dependencies": [{"target": SMS, "embed": True}]}
            and addition["dependencies"][0]["embed"] is True, "expected only embedded SMSFilter dependency")
    ext = overlay["targets"][SMS]
    require(set(ext) == set(app) and ext["type"] == "app-extension" and ext["platform"] == "iOS"
            and ext["sources"] == [{"path": SMS}] and ext["dependencies"] == core
            and ext["configFiles"] == app["configFiles"]
            and set(ext["settings"]) == {"base"}, "unexpected SMSFilter target")
    settings = ext["settings"]["base"]
    expected = {
        "PRODUCT_MODULE_NAME": SMS, "PRODUCT_NAME": SMS, "INFOPLIST_FILE": SMS_INFO,
        "PRODUCT_BUNDLE_IDENTIFIER": "$(inherited).SMSFilter",
    }
    for key, value in expected.items():
        require(settings.get(key) == value, f"unexpected extension {key}")
    for key, enabled in (("APPLICATION_EXTENSION_API_ONLY", True), ("GENERATE_INFOPLIST_FILE", False)):
        value = settings.get(key)
        require(value is enabled or value == ("YES" if enabled else "NO"), f"unexpected extension {key}")
    common = {"TARGETED_DEVICE_FAMILY", "SWIFT_VERSION", "MARKETING_VERSION", "CURRENT_PROJECT_VERSION", "SKIP_INSTALL"}
    require(default["options"].get("deploymentTarget") == {"iOS": "16.0"}
            and all(settings.get(key) == base.get(key) for key in common - {"SKIP_INSTALL"}),
            "deployment target or version mismatch")
    require(settings.keys() <= common | expected.keys() | {"APPLICATION_EXTENSION_API_ONLY", "GENERATE_INFOPLIST_FILE"},
            "unexpected extension setting")


def check_config(text):
    lines = list(photos.xcconfig_lines(text))
    require(len(lines) == 3 and re.fullmatch(r"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*" + IDENTIFIER.pattern, lines[0])
            and re.fullmatch(r"SMS_APP_GROUP\s*=", lines[1])
            and lines[2] == '#include? "App.local.xcconfig"', "unexpected shared xcconfig")


def check_sources(sources):
    entry = False
    for path, source in sources:
        if not path.lower().endswith(".swift"):
            continue
        code = photos.COMMENTS.sub(lambda match: match[1] or " ", source)
        require(not re.search(r'"\s*group\.[a-zA-Z0-9-]', code), f"hardcoded App Group in {path}")
        if path.startswith(("App/", "SMSFilter/", "Packages/CleanerCore/Sources/")):
            require(not NETWORK.search(code), f"network access in {path}")
        if path.startswith("SMSFilter/"):
            require(not re.search(r"\b(?:print|debugPrint|dump|NSLog|os_log|Logger|write|removeItem|createFile)\s*\(", code),
                    f"unexpected logging or file writes in {path}")
            if re.search(r"\bclass\s+MessageFilterExtension\s*:\s*(?:IdentityLookup\.)?ILMessageFilterExtension\b", code):
                entry = "ILMessageFilterQueryHandling" in code
    require(entry, "missing MessageFilterExtension implementation")


def check_repository():
    default = photos.read_project()
    overlay = photos.read_project("project-sms.yml")
    check_specs(default, overlay)
    photos.check_project(default)
    check_config(Path(photos.XCCONFIG).read_text(encoding="utf-8-sig"))
    check_info(photos.load_plist(photos.INFO), extension=False, payload=False)
    check_info(photos.load_plist(SMS_INFO), extension=True, payload=False)
    for folder in ("App", SMS):
        for item in Path(folder).rglob("*"):
            name = item.name.casefold()
            require(not item.is_symlink() and name not in photos.LOCALIZED_INFO
                    and name not in {"plugins", "info.plist"} and not name.endswith((".app", ".appex", ".xpc")),
                    "unexpected embedded bundle or localized InfoPlist resource")
            if folder == SMS and item.suffix.casefold() == ".plist":
                photos.check_usage_keys(photos.load_plist(item), payload=False)
    check_sources(photos.repository_sources())


def main():
    if len(sys.argv) == 1:
        check_repository()
        import verify_sms_cases
        verify_sms_cases.run()
        print("SG-01/03/04 M-01/02: default + SMS specs, shared configuration and offline checks passed")
    elif len(sys.argv) in (3, 4) and sys.argv[1] in ("default", "sms"):
        mode = sys.argv[1]
        check_payload(mode, Path(sys.argv[2]), *sys.argv[3:])
        target = "Payload + ZIP" if len(sys.argv) == 4 else "Payload"
        print(f"PL-01/03/04 U-02 {mode} {target}: permissions, privacy, executables and extension checks passed")
    else:
        sys.exit("usage: verify-sms.py [default|sms <stage/Payload> [<ipa>]]")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, RuntimeError, EOFError, zipfile.BadZipFile) as error:
        sys.exit(f"SG/PL: {error}")
