"""Install the user's WeChat events login item. No credentials are copied."""
import argparse
import os
from pathlib import Path
import plistlib
import subprocess

INSTALLER = Path(__file__).resolve().parent
TOOLS = INSTALLER.parent
HOME = Path.home()
SUPPORT = HOME / "Library/Application Support/WCRSupport"
LABEL = "com.lengxiaocai.wechat-events"
APP = HOME / "Applications/微信消息监听.app"
AGENT = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
DOMAIN = "gui/%d" % os.getuid()


def write(path, obj):
    with path.open("xb") as stream:
        plistlib.dump(obj, stream)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wechat-account", type=Path, required=True)
    parser.add_argument("--keys-file", type=Path, required=True)
    args = parser.parse_args()
    db = args.wechat_account.resolve()
    if db.name != "db_storage":
        db = db / "db_storage"
    keys = args.keys_file.resolve()
    script = TOOLS / "wechat_skill.py"
    if not (db / "message").is_dir() or not keys.is_file() or not script.is_file():
        parser.error("请检查微信目录、密钥文件和技能脚本路径")
    config = SUPPORT / "events-config.plist"
    if any(p.exists() for p in (APP, AGENT, config)):
        parser.error("已存在应用或配置，请先核对已有安装")
    os.umask(0o077)
    SUPPORT.mkdir(parents=True, exist_ok=True)
    AGENT.parent.mkdir(parents=True, exist_ok=True)
    contents = APP / "Contents"
    binary = contents / "MacOS/WeChatEventsLogin"
    binary.parent.mkdir(parents=True)
    write(contents / "Info.plist", dict(
        CFBundleName="微信消息监听", CFBundleDisplayName="微信消息监听",
        CFBundleIdentifier=LABEL, CFBundlePackageType="APPL", CFBundleVersion="1",
        CFBundleShortVersionString="1.0", CFBundleExecutable=binary.name,
        LSUIElement=True, NSHighResolutionCapable=True))
    subprocess.run(["/usr/bin/clang", "-fobjc-arc", "-Os", "-framework", "AppKit",
                    str(INSTALLER / "WeChatEventsLogin.m"), "-o", str(binary)], check=True)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(APP)], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(APP)], check=True)
    launcher = HOME / "Applications/会话簿.app"
    if not launcher.exists():
        subprocess.run(["/usr/bin/osacompile", "-o", str(launcher),
                        str(INSTALLER / "OpenWeChatConsole.applescript")], check=True)
    write(config, dict(Console=True, Database=str(db), Script=str(script), Keys=str(keys)))
    write(AGENT, dict(Label=LABEL, ProgramArguments=["/usr/bin/open", "-g", "-W", str(APP)],
                      RunAtLoad=True, KeepAlive=True, ThrottleInterval=30,
                      LimitLoadToSessionType="Aqua", AssociatedBundleIdentifiers=[LABEL]))
    subprocess.run(["/usr/bin/plutil", "-lint", str(AGENT)], check=True)
    subprocess.run(["/bin/launchctl", "bootstrap", DOMAIN, str(AGENT)], check=True)


if __name__ == "__main__":
    main()
