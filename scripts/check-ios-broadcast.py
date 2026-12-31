"""Check the native ReplayKit extension and its signing boundary before distribution."""
import plistlib
import subprocess
import sys
from pathlib import Path


def require(ok, description):
    if not ok:
        raise SystemExit("屏幕直播扩展检查失败，请核对" + description)


def signed(path):
    subprocess.run(["codesign", "--verify", "--strict", str(path)], check=True)
    return plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", str(path)], stderr=subprocess.DEVNULL))


def main(app, mode):
    require(mode in ("unsigned", "signed", "simulator"), "构建类型")
    extension = app / "PlugIns" / "SoSoBroadcast.appex"
    require(extension.is_dir() and not extension.is_symlink(), "扩展目录")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    ext = plistlib.loads((extension / "Info.plist").read_bytes())
    bundle = info["CFBundleIdentifier"]
    require(ext["CFBundleIdentifier"] == bundle + ".broadcast", "应用标识")
    require(ext["CFBundleExecutable"] == "SoSoBroadcast", "扩展文件")
    for key in ("CFBundleVersion", "CFBundleShortVersionString", "CFBundleSupportedPlatforms", "UIDeviceFamily", "MinimumOSVersion"):
        require(info[key] == ext[key], key)
    require(info["SoSoAssistGroup"] == ext["SoSoAssistGroup"], "共享凭证组")
    spec = ext["NSExtension"]
    require(spec["NSExtensionPointIdentifier"] == "com.apple.broadcast-services-upload"
            and spec["NSExtensionPrincipalClass"] == "SoSoBroadcast.SampleHandler"
            and spec["RPBroadcastProcessMode"] == "RPBroadcastProcessModeSampleBuffer", "系统直播入口")
    require((extension / "PrivacyInfo.xcprivacy").is_file(), "隐私清单")
    binary = str(extension / ext["CFBundleExecutable"])
    subprocess.run(["xcrun", "lipo", binary, "-verify_arch", "arm64"], check=True)
    platform = "IOSSIMULATOR" if mode == "simulator" else "IOS"
    details = subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
    require("platform " + platform in (line.strip() for line in details.splitlines()), "目标平台")
    if mode == "signed":
        require((extension / "embedded.mobileprovision").is_file(), "扩展签名描述文件")
        parent, child = signed(app), signed(extension)
        team = "com.apple.developer.team-identifier"
        require(parent[team] and parent[team] == child[team], "签名团队")
        identity = parent["application-identifier"]
        require(identity.endswith("." + bundle) and child["application-identifier"] == identity + ".broadcast", "签名标识")
        group = identity + ".assist"
        require(group == info["SoSoAssistGroup"] and parent["keychain-access-groups"] == [identity, group]
                and child["keychain-access-groups"] == [group], "直播扩展专属凭证组")
    else:
        require(not (extension / "embedded.mobileprovision").exists(), "描述文件")
        status = subprocess.run(["codesign", "-d", str(extension)], stderr=subprocess.DEVNULL).returncode
        require((status == 0) == (mode == "simulator"), "签名状态")
    print("PASS: embedded phone broadcast extension (" + mode + ")")


if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2])
