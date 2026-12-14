"""Isolated fixtures for verify-sms.py. No Apple SDK, signing or real app files."""
from copy import deepcopy
from importlib import import_module
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import warnings
import zipfile

v = import_module("verify-sms")
reject = v.photos.expect_rejection


def changed(spec, path, value):
    result = owner = deepcopy(spec)
    *parents, key = path.split(".")
    for part in parents:
        owner = owner[part]
    owner[key] = value
    return result


def spec_cases():
    default = v.photos.read_project()
    overlay = v.photos.read_project("project-sms.yml")
    # Both quoted and unquoted Xcode booleans are valid in XcodeGen.
    quoted = deepcopy(overlay)
    quoted["targets"][v.SMS]["settings"]["base"].update(
        APPLICATION_EXTENSION_API_ONLY="YES", GENERATE_INFOPLIST_FILE="NO"
    )
    v.check_specs(default, quoted)
    count = 0
    for path, value, reason in [
        ("targets.Extra", {"type": "app-extension"}, "standalone"),
        ("targets.iPhoneCleaner.dependencies", [{"target": "SMSFilter", "embed": True}], "standalone"),
        ("targets.iPhoneCleaner.sources", [{"path": "SMSFilter"}], "standalone"),
        ("targets.iPhoneCleaner.settings.base.SMS_APP_GROUP[sdk=iphoneos*]", "", "app setting"),
        ("targets.iPhoneCleaner.settings.base.CODE_SIGN_ENTITLEMENTS", "App.entitlements", "app setting"),
    ]:
        count += reject(v.check_specs, reason, changed(default, path, value), overlay)

    for path, value, reason in [
        ("include", ["other.yml"], "overlay"),
        ("targets.Extra", {"type": "app-extension"}, "overlay"),
        ("targets.iPhoneCleaner.dependencies", [], "embedded"),
        ("targets.iPhoneCleaner.dependencies", [{"target": "SMSFilter", "embed": False}], "embedded"),
        ("targets.iPhoneCleaner.dependencies", [{"target": "SMSFilter", "embed": 1}], "embedded"),
        ("targets.iPhoneCleaner.settings", {"base": {"INFOPLIST_FILE": ""}}, "embedded"),
        ("targets.SMSFilter.type", "framework", "target"),
        ("targets.SMSFilter.configFiles.Release", "Config/Other.xcconfig", "target"),
        ("targets.SMSFilter.settings.configs", {"Debug": {"PRODUCT_NAME": "Other"}}, "target"),
        ("targets.SMSFilter.settings.base.PRODUCT_BUNDLE_IDENTIFIER", "other.SMSFilter", "IDENTIFIER"),
        ("targets.SMSFilter.settings.base.MARKETING_VERSION", "0.0.0", "version mismatch"),
        ("targets.SMSFilter.settings.base.APPLICATION_EXTENSION_API_ONLY", False, "API_ONLY"),
        ("targets.SMSFilter.settings.base.GENERATE_INFOPLIST_FILE", True, "GENERATE"),
        ("targets.SMSFilter.settings.base.INFOPLIST_FILE[sdk=iphoneos*]", "", "extension setting"),
        ("targets.SMSFilter.settings.base.INFOPLIST_KEY_NSRemindersUsageDescription", "", "extension setting"),
        ("targets.SMSFilter.settings.base.CODE_SIGN_ENTITLEMENTS", "SMS.entitlements", "extension setting"),
    ]:
        count += reject(v.check_specs, reason, default, changed(overlay, path, value))
    config = Path(v.photos.XCCONFIG).read_text(encoding="utf-8")
    count += reject(v.check_config, "xcconfig", config + "\nSMS_APP_GROUP[sdk=iphoneos*] = group.example")
    for extension, path in [(False, v.photos.INFO), (True, v.SMS_INFO)]:
        info = {**v.photos.load_plist(path), v.GROUP: "group.test"}
        count += reject(v.check_info, v.GROUP, info, extension=extension, payload=False)
    info = {**v.photos.load_plist(v.SMS_INFO), "CFBundleIdentifier": "org.test.hardcoded"}
    count += reject(v.check_info, "extension plist", info, extension=True, payload=False)

    entry = ("SMSFilter/Test.swift", "class MessageFilterExtension: ILMessageFilterExtension, ILMessageFilterQueryHandling {}")
    v.check_sources([entry, ("App/A.swift", 'let s = "group." // URLSession')])
    for path, code in [
        ("App/A.swift", 'let id = #"group.test.app"#'),
        ("SMSFilter/A.swift", 'let id = "group.foo"'),
        ("SMSFilter/A.swift", "context.deferQueryRequestToNetwork { }"),
        ("SMSFilter/A.swift", "import Network"),
        ("SMSFilter/A.swift", "print(request.sender)"),
        ("SMSFilter/A.swift", "try data.write(to: url)"),
        ("Packages/CleanerCore/Sources/A.swift", "URLSession.shared"),
        ("SMSFilter/A.swift", 'URL(string: "https://example.invalid")'),
    ]:
        count += reject(v.check_sources, path, [entry, (path, code)])
    return count


def write_bundle(folder, product, identifier):
    folder.mkdir(parents=True)
    info = {"CFBundleIdentifier": identifier, "CFBundleExecutable": product, v.GROUP: ""}
    if product == v.SMS:
        info.update(CFBundlePackageType="XPC!", NSExtension={
            "NSExtensionPointIdentifier": "com.apple.identitylookup.message-filter",
            "NSExtensionPrincipalClass": "SMSFilter.MessageFilterExtension",
        })
    else:
        info.update(CFBundlePackageType="APPL", **v.photos.USAGES, **{v.photos.LIMITED_ALERT: True})
        (folder / "PrivacyInfo.xcprivacy").write_bytes(Path(v.photos.PRIVACY).read_bytes())
    (folder / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    binary = folder / product
    binary.write_bytes(b"fake executable")
    binary.chmod(0o755)
    return info


def zip_cases(root, mode):
    payload = root / "Payload"
    ipa = root / "fixture.zip"
    binary = v.EXT + "/" + v.SMS if mode == "sms" else v.MAIN + "/" + v.APP
    members = {p.relative_to(root).as_posix(): p.read_bytes() for p in payload.rglob("*") if p.is_file()}

    def archive(*, extra=None, skip=None, change=None, permissions=None, directories=False):
        with zipfile.ZipFile(ipa, "w") as out:
            if directories:
                for path in [payload, *payload.rglob("*")]:
                    if path.is_dir():
                        out.write(path, path.relative_to(root).as_posix())
            for name, data in members.items():
                if name == skip:
                    continue
                item = zipfile.ZipInfo(name)
                item.create_system = 3
                item.external_attr = (permissions if permissions and name == binary else 0o100755) << 16
                out.writestr(item, data[::-1] if name == change else data, zipfile.ZIP_DEFLATED)
            if extra:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)  # deliberate duplicate
                    out.writestr(extra, b"")

    for explicit in (False, True):
        archive(directories=explicit)
        v.check_payload(mode, payload, ipa)
    count = reject(v.safe_path, "unsafe", "Payload\\foo")  # ZipInfo rewrites backslashes on Windows.
    for args, reason in [
        ({"extra": "../outside"}, "unsafe"),
        ({"extra": "/Payload/foo"}, "unsafe"),
        ({"extra": "Payload//foo"}, "unsafe"),
        ({"extra": "Payload/./foo"}, "unsafe"),
        ({"extra": binary}, "ambiguous"),
        ({"extra": v.MAIN + "/PlugIns/Other.appex/"}, "unexpected"),
        ({"extra": v.MAIN + "/en.lproj/InfoPlist.strings"}, "unexpected"),
        ({"skip": binary}, "missing"),
        ({"permissions": stat.S_IFLNK | 0o777}, "type"),
        ({"permissions": 0o100644}, "non-executable"),
    ]:
        archive(**args)
        count += reject(v.check_payload, reason, mode, payload, ipa)
    for name in members:
        archive(change=name)
        count += reject(v.check_payload, "contents differ", mode, payload, ipa)
    return count


def payload_cases(root):
    payload = root / "Payload"
    app, ext = root / v.MAIN, root / v.EXT
    main = write_bundle(app, v.APP, "org.test.app")
    v.check_payload("default", payload)
    count = zip_cases(root, "default")
    count += reject(v.check_payload, "expected only PlugIns", "sms", payload)
    ext.parent.mkdir()
    count += reject(v.check_payload, "unexpected app or extension", "default", payload)
    ext.parent.rmdir()
    extra = app / "hidden.APPEX"
    extra.mkdir()
    count += reject(v.check_payload, "unexpected app or extension", "default", payload)
    extra.rmdir()
    hidden = app / "Resource.bundle/Info.plist"
    hidden.parent.mkdir()
    hidden.write_bytes(plistlib.dumps({"NSExtension": {}}))
    count += reject(v.check_payload, "unexpected embedded extension", "default", payload)
    hidden.unlink()
    hidden.parent.rmdir()
    privacy = app / "PrivacyInfo.xcprivacy"
    original = privacy.read_bytes()
    privacy.write_bytes(plistlib.dumps({"NSPrivacyTracking": True}))
    count += reject(v.check_payload, "tracking", "default", payload)
    privacy.write_bytes(original)
    sms = write_bundle(ext, v.SMS, "org.test.app.SMSFilter")
    v.check_payload("sms", payload)
    count += zip_cases(root, "sms")
    count += reject(v.check_payload, "unexpected app or extension", "default", payload)
    for path, reason in [
        (ext.parent / "Other.appex", "unexpected app or extension"),
        (ext.parent / "extra", "expected only PlugIns"),
        (ext / "zh.lproj/InfoPlist.stringsdict", "localized"),
        (app / "InfoPlist.xcstrings", "localized"),
    ]:
        path.parent.mkdir(exist_ok=True)
        path.touch()
        count += reject(v.check_payload, reason, "sms", payload)
        path.unlink()
    if os.name == "posix":
        link = ext / "symlink"
        link.symlink_to(app / "Info.plist")
        count += reject(v.check_payload, "invalid staged file", "sms", payload)
        link.unlink()
        for binary in [app / v.APP, ext / v.SMS]:
            binary.chmod(0o644)
            count += reject(v.check_payload, "non-executable", "sms", payload)
            binary.chmod(0o755)

    for folder, info in [(app, main), (ext, sms)]:
        binary = folder / info["CFBundleExecutable"]
        binary.write_bytes(b"")
        count += reject(v.check_payload, "empty", "sms", payload)
        binary.write_bytes(b"fake executable")
        path = folder / "Info.plist"
        for invalid in [b"invalid", b'<plist><dict><key>K</key><true/><key>K</key><false/></dict></plist>']:
            path.write_bytes(invalid)
            count += reject(v.check_payload, "unreadable plist", "sms", payload)
        path.write_bytes(plistlib.dumps({k: val for k, val in info.items() if k != v.GROUP}))
        count += reject(v.check_payload, v.GROUP, "sms", payload)
        for key, value, reason in [
            (v.GROUP, "group.test", "inconsistent"),
            (v.GROUP + "~iphone", "", "override"),
            ("CFBundleExecutable", "../SMSFilter", "CFBundleExecutable"),
            ("CFBundleIdentifier", "unqualified", "CFBundleIdentifier"),
            ("NSRemindersUsageDescription", "", "forbidden"),
            ("NSContactsUsageDescription", "wrong", "NSContactsUsageDescription"),
            ("ILMessageFilterExtensionNetworkURL", "", "network URL"),
        ]:
            path.write_bytes(plistlib.dumps({**info, key: value}))
            count += reject(v.check_payload, reason, "sms", payload)
        path.write_bytes(plistlib.dumps(info))

    for bad in ["org.test.app", "org.test.app.", "org.test.app2.filter", "org.other.app.SMS", "a..b", 1]:
        (ext / "Info.plist").write_bytes(plistlib.dumps({**sms, "CFBundleIdentifier": bad}))
        count += reject(v.check_payload, "CFBundleIdentifier", "sms", payload)
    for key, value, reason in [
        ("NSExtensionPointIdentifier", "other", "NSExtension"),
        ("NSExtensionPrincipalClass", "$(PRODUCT_MODULE_NAME).MessageFilterExtension", "NSExtension"),
        ("NSExtensionAttributes", {"ILMessageFilterExtensionNetworkURL": "https://example.invalid"}, "network URL"),
    ]:
        bad = {**sms, "NSExtension": {**sms["NSExtension"], key: value}}
        (ext / "Info.plist").write_bytes(plistlib.dumps(bad))
        count += reject(v.check_payload, reason, "sms", payload)
    for group in [None, 1, " ", "group.", "bad.name", "group.a..b", "group.a/b", "group.a ", "$(SMS_APP_GROUP)"]:
        for folder, info in [(app, main), (ext, sms)]:
            altered = {**info, v.GROUP: group}
            if group is None:
                del altered[v.GROUP]
            (folder / "Info.plist").write_bytes(plistlib.dumps(altered))
        count += reject(v.check_payload, v.GROUP, "sms", payload)
    for folder, info in [(app, main), (ext, sms)]:
        (folder / "Info.plist").write_bytes(plistlib.dumps({**info, v.GROUP: "group.org.test-1"}))
    v.check_payload("sms", payload)
    (ext / "Info.plist").write_bytes(plistlib.dumps({**sms, v.GROUP: "group.org.test-2"}))
    count += reject(v.check_payload, "inconsistent", "sms", payload)
    return count


def workflow_cases(root):
    workflow = v.photos.read_project(".github/workflows/build-ios-unsigned.yml")
    # PyYAML treats an unquoted 'on' as a boolean.
    trigger = workflow.get("on", workflow.get(True))
    v.require(set(trigger) == {"workflow_dispatch"}, "expected a manual build only")
    option = trigger["workflow_dispatch"]["inputs"]["include_sms_extension"]
    v.require(option["type"] == "boolean" and option["default"] is False, "expected opt-in only")
    steps = workflow["jobs"]["build"]["steps"]
    choice = next(step for step in steps if step.get("id") == "variant")
    v.require(choice["env"]["INCLUDE_SMS_EXTENSION"] == "${{ inputs.include_sms_extension }}", "wrong input")
    if not sys.platform.startswith("linux"):
        return
    for step in steps:
        if "run" in step:
            subprocess.run(["bash", "-n"], input=step["run"], text=True, check=True)
    output = root / "outputs"
    for value in (None, "", "false", "0", "TRUE", "true"):
        output.write_text("", encoding="utf-8")
        env = {"PATH": os.environ["PATH"], "RUNNER_TEMP": str(root), "GITHUB_OUTPUT": str(output)}
        if value is not None:
            env["INCLUDE_SMS_EXTENSION"] = value
        subprocess.run(["bash"], cwd=root, env=env, input=choice["run"], text=True, check=True)
        result = dict(line.split("=", 1) for line in output.read_text(encoding="utf-8").splitlines())
        actual = result["mode"], result["spec"], result["artifact"]
        expected = (("sms", "project-sms.yml", "iPhoneCleaner-with-sms-extension-unsigned") if value == "true"
                    else ("default", "project.yml", "iPhoneCleaner-unsigned"))
        v.require(actual == expected, "incorrect workflow variant")
    print("Manual workflow: Bash syntax and 6 variant cases passed (omitted, empty, false, 0, TRUE, true)")


def run():
    specs = spec_cases()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        workflow_cases(root)
        duplicate = root / "duplicate.yml"
        duplicate.write_text("targets:\n  SMSFilter: {}\n  SMSFilter: {}\n", encoding="utf-8")
        specs += reject(v.photos.read_project, "duplicate key", duplicate)
        bundles = payload_cases(root)
    print(f"SMS fixtures: {specs} spec/source and {bundles} Payload/ZIP negatives passed")
