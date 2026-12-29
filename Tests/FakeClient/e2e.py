#!/usr/bin/env python3
"""仅由用户运行；客户端和数据全部属于本轮临时测试。"""
import ctypes
import fcntl
import json
import os
import platform
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[2]
SOURCE_APP = PROJECT / "build/MultiRun.app"
APP = SOURCE_APP
CLI = APP / "Contents/Helpers/multirun"
MANAGER = APP / "Contents/MacOS/MultiRun"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SELECTORS = ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH")
ALLOWED = {"HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "LANG", "SSH_AUTH_SOCK", "COMMAND_MODE", "__CF_USER_TEXT_ENCODING"}
LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")
LIBPROC.proc_pidpath.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
LIBPROC.proc_pidpath.restype = ctypes.c_int


def process_path(pid):
    buffer = ctypes.create_string_buffer(4096)
    if LIBPROC.proc_pidpath(pid, buffer, len(buffer)) <= 0:
        return None
    return Path(os.fsdecode(buffer.value)).resolve()


class Harness:
    def __init__(self):
        self.root = Path(tempfile.mkdtemp(prefix="mr", dir="/private/tmp")).resolve()
        self.log = self.root / "logs/launches.jsonl"
        self.env = dict(os.environ)
        for key in ("MULTIRUN_UPDATE_FEED", "MULTIRUN_UPDATE_KEY"):
            self.env.pop(key, None)
        self.env.update(HOME=str(self.root / "user"), MULTIRUN_HOME=str(self.root), MULTIRUN_QUIET="1", MULTIRUN_LANGUAGE="zh-Hans", CLAUDE_CONFIG_DIR="E2E_DO_NOT_INHERIT", CODEX_HOME="E2E_DO_NOT_INHERIT",
                        ANTHROPIC_API_KEY="E2E_DO_NOT_INHERIT", OPENAI_API_KEY="E2E_DO_NOT_INHERIT", MULTIRUN_E2E_SECRET="E2E_DO_NOT_INHERIT")
        self.apps = {}
        self.children = []
        self.manager = None
        self.terminator = self.root / "TerminateApplication"
        self.profile_actions = self.root / "ProfileActions"
        self.passed = 0
        self.failed = 0

    def check(self, name, condition):
        if not condition:
            self.failed += 1
            print("失败：" + name, flush=True)
            raise AssertionError(name)
        self.passed += 1
        print("通过：" + name, flush=True)

    def wait(self, predicate, description, timeout=22):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = predicate()
            if value:
                return value
            time.sleep(0.15)
        raise TimeoutError(description)

    def command(self, *arguments, success=True, timeout=25):
        result = subprocess.run([str(CLI), *arguments], env=self.env, capture_output=True, text=True, timeout=timeout)
        if success and result.returncode:
            raise RuntimeError("命令行操作失败：" + result.stderr.strip())
        return result

    def english_commands(self):
        previous = dict(self.env)
        # 另用一个空的根目录：这里的列表不带前面步骤起的中文名字。
        self.env.update(MULTIRUN_HOME=str(self.root / "english"), MULTIRUN_LANGUAGE="en")
        try:
            added = self.command("add", "claude", "Work").stdout
            listed = self.command("list").stdout
            refused = self.command("add", "claude", "Work", success=False)
            usage = self.command("help").stdout
        finally:
            self.env = previous
        def english(text):
            return bool(text) and not any("\u3000" <= c <= "\u9fff" or "\uff00" <= c <= "\uffef" for c in text)
        self.check("英文 add 和 list 没有汉字", english(added) and english(listed) and "claude/Work" in listed and "Not running" in listed)
        self.check("英文报错说明重名", refused.returncode != 0 and english(refused.stderr) and "already has a profile" in refused.stderr)
        self.check("英文用法说明", english(usage) and usage.startswith("Usage:"))

    def entries(self):
        return json.loads(self.command("list", "--json").stdout)

    def entry(self, identifier):
        return next(row for row in self.entries() if row["id"] == identifier)

    def records(self):
        if not self.log.exists():
            return []
        rows = []
        for line in self.log.read_text().splitlines():
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                pass
        return rows

    def record(self, pid):
        return self.wait(lambda: next((row for row in self.records() if row["pid"] == pid), None), "等待假客户端日志")

    def owned(self, pid):
        path = process_path(pid)
        return path is not None and path.is_relative_to(self.root)

    def stop_owned(self, pid, force=False):
        if self.owned(pid):
            os.kill(pid, signal.SIGTERM)
            try:
                self.wait(lambda: not self.owned(pid), "等待临时客户端退出", timeout=8)
            except TimeoutError:
                if not force:
                    raise
                if self.owned(pid):
                    os.kill(pid, signal.SIGKILL)
                    self.wait(lambda: not self.owned(pid), "清理无响应的临时客户端", timeout=5)

    def spawn(self, executable, arguments=(), environment=None):
        child = subprocess.Popen([str(executable), *arguments], env=environment or self.env,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.children.append(child)
        # 回收直接启动的子进程，避免僵尸进程影响内核存活检查。
        threading.Thread(target=child.wait, daemon=True).start()
        return child

    def clean_environment(self, entry=None):
        result = {key: value for key, value in os.environ.items() if key in ALLOWED or key.startswith("LC_")}
        result["HOME"] = str(self.root / "user")
        if entry:
            home = str(self.root / "profiles" / entry["folder"] / "home")
            if entry["client"] == "claude":
                result["CLAUDE_CONFIG_DIR"] = home
            else:
                result.update(CODEX_HOME=home, CODEX_SQLITE_HOME=home, CODEX_ELECTRON_USER_DATA_PATH=entry["dataDirectory"])
        return result

    @staticmethod
    def sign(app):
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(app)], check=True, capture_output=True)

    def prepare(self):
        global APP, CLI, MANAGER
        APP = self.root / "MultiRun.app"
        shutil.copytree(SOURCE_APP, APP, symlinks=True)
        info_file = APP / "Contents/Info.plist"
        info = plistlib.loads(info_file.read_bytes())
        info.pop("MRUpdatePublicKey", None)
        info.pop("CFBundleURLTypes", None)
        info["CFBundleIdentifier"] = "dev.multirun.e2e." + self.root.name
        info_file.write_bytes(plistlib.dumps(info))
        self.sign(APP)
        CLI = APP / "Contents/Helpers/multirun"
        MANAGER = APP / "Contents/MacOS/MultiRun"
        (self.root / "user").mkdir()
        subprocess.run([str(PROJECT / "Tests/FakeClient/build-profile-actions.sh"), str(self.profile_actions)], check=True, timeout=120)
        binary = self.root / "FakeClient"
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-O", "-framework", "AppKit",
                        "-target", platform.machine() + "-apple-macosx14.0", "-module-cache-path", str(PROJECT / ".build/clang"),
                        str(PROJECT / "Tests/FakeClient/Client.swift"), "-o", str(binary)], check=True, timeout=120)
        subprocess.run(["xcrun", "swiftc", "-disable-sandbox", "-parse-as-library", "-swift-version", "5", "-O", "-framework", "AppKit",
                        "-target", platform.machine() + "-apple-macosx14.0", "-module-cache-path", str(PROJECT / ".build/clang"),
                        str(PROJECT / "Tests/FakeClient/TerminateApplication.swift"), "-o", str(self.terminator)], check=True, timeout=120)
        for client in ("claude", "codex"):
            app = self.root / ("Fake-" + client + ".app")
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/Resources").mkdir()
            shutil.copy2(binary, app / "Contents/MacOS/FakeClient")
            shutil.copy2(APP / "Contents/Resources/AppIcon.icns", app / "Contents/Resources/AppIcon.icns")
            info = {"CFBundleName": "MultiRun 测试 " + client, "CFBundleIdentifier": "dev.multirun.fake" + client,
                    "CFBundleExecutable": "FakeClient", "CFBundlePackageType": "APPL", "CFBundleIconFile": "AppIcon",
                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "LSUIElement": True,
                    "LSMinimumSystemVersion": "14.0", "MultiRunLogDirectory": str(self.log.parent)}
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            self.sign(app)
            self.apps[client] = app
            self.env["MULTIRUN_" + client.upper() + "_APP"] = str(app)
        self.check("三个开关均指向本轮临时目录", all(Path(self.env[key]).resolve().is_relative_to(self.root)
                   for key in ("MULTIRUN_HOME", "MULTIRUN_CLAUDE_APP", "MULTIRUN_CODEX_APP")))
        rows = self.entries()
        self.check("MULTIRUN_HOME 生效，列表锁位于临时根目录", (self.root / "support/profiles.lock").exists())
        self.check("初始列表只有两个默认配置", len(rows) == 2 and all(row["origin"] == "system" for row in rows))
        for client in ("claude", "codex"):
            row = next(row for row in rows if row["client"] == client)
            self.check(client + " 官方路径和 bundle id 确为假客户端", row["applicationPath"] is not None
                       and Path(row["applicationPath"]).resolve() == self.apps[client]
                       and row["bundleIdentifier"] == "dev.multirun.fake" + client)

    def add(self, client, name):
        self.command("add", client, name)
        return next(row for row in self.entries() if row["client"] == client and row["name"] == name)

    def open(self, entry):
        selector = entry["client"] + "/default" if entry["origin"] == "system" else entry["id"]
        return int(self.command("open", selector).stdout.strip())

    def quit(self, entry, pid):
        self.command("quit", entry["id"])
        self.wait(lambda: not self.owned(pid), "等待配置退出")

    def verify_launch(self, entry, pid):
        row = self.record(pid)
        client = entry["client"]
        self.check(client + " 运行进程确为假客户端", row["bundleIdentifier"] == "dev.multirun.fake" + client)
        if entry["origin"] == "system":
            self.check(client + " 默认实例使用官方假客户端", Path(row["bundlePath"]).resolve() == self.apps[client])
            self.check(client + " 默认实例不带隔离参数或目录变量", row["userDataDir"] is None and all(row[key] is None for key in SELECTORS))
        else:
            bundle = Path(row["bundlePath"]).resolve()
            self.check(client + " " + entry["name"] + " 从自己的副本启动", bundle.parent == self.root / "support/Runtimes.noindex" / entry["id"])
            self.check(client + " " + entry["name"] + " 有自定义图标", (bundle / "Icon\r").exists())
            self.check(client + " " + entry["name"] + " 使用正确数据目录", Path(row["userDataDir"]).resolve() == Path(entry["dataDirectory"]).resolve())
            home = self.profile_home(entry)
            keys = ("CLAUDE_CONFIG_DIR",) if client == "claude" else ("CODEX_HOME", "CODEX_SQLITE_HOME")
            self.check(client + " " + entry["name"] + " 使用正确 home", all((row[key] is None if home is None else row[key] and Path(row[key]).resolve() == home.resolve()) for key in keys))
            if client == "codex":
                self.check("Codex 保留 CODEX_ELECTRON_USER_DATA_PATH", row["CODEX_ELECTRON_USER_DATA_PATH"] == entry["dataDirectory"])
        denied = {"ANTHROPIC_API_KEY", "OPENAI_API_KEY", "MULTIRUN_HOME", "MULTIRUN_QUIET", "MULTIRUN_LANGUAGE", "MULTIRUN_CLAUDE_APP", "MULTIRUN_CODEX_APP", "MULTIRUN_E2E_SECRET"}
        self.check(client + " 调用者环境没有泄漏", not denied.intersection(row["otherEnvironmentKeys"])
                   and all(row[key] != "E2E_DO_NOT_INHERIT" for key in SELECTORS))
        return row

    def coexistence(self, client):
        a, b = self.add(client, "A"), self.add(client, "B")
        self.check(client + " 配置目录独立", a["dataDirectory"] != b["dataDirectory"])
        pa, pb = self.open(a), self.open(b)
        self.check(client + " 同时运行两个账号", pa != pb and self.owned(pa) and self.owned(pb))
        self.verify_launch(a, pa)
        self.verify_launch(b, pb)
        icons = [self.icon_contents(self.runtime(entry)) for entry in (a, b)]
        self.check(client + " A、B 的图标内容非空且不同", bool(icons[0]) and bool(icons[1]) and icons[0] != icons[1])
        self.check(client + " 重复打开返回相同 pid", self.open(a) == pa)
        self.quit(a, pa)
        self.check(client + " 退出 A 不影响 B", self.owned(pb))
        default = next(row for row in self.entries() if row["client"] == client and row["origin"] == "system")
        pd = self.open(default)
        self.verify_launch(default, pd)
        self.check(client + " 独立实例先开、默认后开能够共存", pd != pb and self.owned(pd) and self.owned(pb))
        self.quit(default, pd)
        self.check(client + " 允许退出默认配置且不影响独立配置", not self.owned(pd) and self.owned(pb))
        self.quit(b, pb)
        pd = self.open(default)
        pa = self.open(a)
        self.check(client + " 默认先开、独立后开能够共存", pd != pa and self.owned(pd) and self.owned(pa))
        self.quit(a, pa)
        self.quit(default, pd)
        return a, b

    def profile_home(self, entry):
        if entry["client"] == "claude" and entry.get("group"):
            if entry["group"] == "default":
                return None
            return self.root / "profiles" / ("claude-g-" + entry["group"][:8].lower()) / "home"
        return self.root / "profiles" / entry["folder"] / "home"

    def account_features(self, a):
        client = a["client"]
        home = self.profile_home(a)
        home.mkdir(parents=True, exist_ok=True)
        if client == "codex":
            (home / "config.toml").write_text("model = 'synthetic'\n")
            (home / "auth.json").write_text('{"synthetic_auth":"must-not-copy"}')
            (home / "sessions").mkdir(exist_ok=True)
            (home / "sessions/test.jsonl").write_text('{"synthetic_session":true}\n')
        else:
            Path(a["dataDirectory"], "synthetic-auth").write_text("合成登录，不是真实凭证")
        running = self.open(a)
        history_flags = ["--with-history"] if client == "codex" else []
        refused = self.command("duplicate", a["id"], "未确认副本", *history_flags, success=False)
        self.check(client + " 复制运行中的配置要求 --quit", refused.returncode != 0 and self.owned(running))
        self.command("duplicate", a["id"], "复制结果", *(["--quit"] if client == "claude" else []))
        duplicate = next(row for row in self.entries() if row["client"] == client and row["name"] == "复制结果")
        restarted = self.entry(a["id"])["pid"]
        self.check(client + " 复制后重新打开来源且身份独立", (restarted != running if client == "claude" else restarted == running) and self.owned(restarted)
                   and duplicate["id"] != a["id"] and duplicate["folder"] != a["folder"])
        self.quit(a, restarted)
        copied_home = self.profile_home(duplicate)
        if client == "codex":
            self.check("Codex 默认只复制设置", (copied_home / "config.toml").exists()
                       and not (copied_home / "auth.json").exists() and not (copied_home / "sessions").exists())
            self.command("duplicate", a["id"], "带历史的副本", "--with-history")
            history = next(row for row in self.entries() if row["client"] == client and row["name"] == "带历史的副本")
            self.check("Codex 复制会话历史且内容不变",
                       (self.profile_home(history) / "sessions/test.jsonl").read_bytes() == (home / "sessions/test.jsonl").read_bytes())
        else:
            self.check("Claude 复制现有登录数据", Path(duplicate["dataDirectory"], "synthetic-auth").read_text() == "合成登录，不是真实凭证")
        self.command("group", "create", client, "验收团队")
        catalog = json.loads((self.root / "support/profiles.json").read_text())
        group = next(row for row in catalog["groups"] if row["client"] == client and row["name"] == "验收团队")
        shared = self.root / "profiles" / (client + "-g-" + group["id"][:8].lower()) / "home"
        if client == "codex":
            (home / "AGENTS.md").write_text("自己的规则")
            (shared / "AGENTS.md").write_text("团队规则")
        self.command("group", "set", a["id"], "验收团队")
        grouped = self.entry(a["id"])
        same = [row for row in self.entries() if row["client"] == client]
        first = next(index for index, row in enumerate(self.entries(), 1) if row["client"] == client)
        self.check(client + " 进分组的分身排到没分组的后面", same[-1]["id"] == a["id"])
        self.check(client + " move 不能把分身移出自己的分组", self.command("move", a["id"], str(first), success=False).returncode != 0)
        pid = self.open(grouped)
        self.verify_launch(grouped, pid)
        self.check(client + " 改分组后从正确目录重新打开", grouped.get("group") == group["id"])
        if client == "codex":
            self.check("Codex 分组只共享规则且保留自己的 config.toml", (home / "AGENTS.md").is_symlink()
                       and (home / "AGENTS.md").read_text() == "团队规则" and not (home / "config.toml").is_symlink()
                       and (home / "config.toml").read_text() == "model = 'synthetic'\n")
        self.quit(grouped, pid)
        self.command("group", "set", a["id"], "none")
        if client == "codex":
            self.check("退出 Codex 分组后恢复自己的规则", not (home / "AGENTS.md").is_symlink() and (home / "AGENTS.md").read_text() == "自己的规则")
        self.command("group", "delete", client, "验收团队", "--yes")
        self.check(client + " 删除空分组使用隔离废纸篓", not shared.exists())

    def imported_alias(self, client):
        external = self.root / ("external-" + client)
        data, home = external / "data", external / "home"
        data.mkdir(parents=True); home.mkdir()
        sentinel = data / "sentinel"
        sentinel.write_text("外部数据不改动")
        alias = ("alias imported-" + client + "='open -n -a " + ("Claude" if client == "claude" else "Codex")
                 + " --env " + ("CLAUDE_CONFIG_DIR" if client == "claude" else "CODEX_HOME") + "=" + str(home)
                 + " --args --user-data-dir=" + str(data) + "'\n")
        with (self.root / "user/.zshrc").open("a") as file:
            file.write(alias)
        candidates = json.loads(self.profile_command("scan"))
        candidate = next(row for row in candidates if Path(row["data"]).resolve() == data.resolve())
        identifier = self.profile_command("import", candidate["id"])
        imported = self.entry(identifier)
        self.check(client + " 别名导入记录外部路径", imported["origin"] == "imported" and Path(imported["importedData"]).resolve() == data.resolve())
        self.command("remove", identifier)
        self.check(client + " 移除导入配置不改外部数据", sentinel.read_text() == "外部数据不改动" and set(data.iterdir()) == {sentinel})

    def launcher_fallback(self, entry):
        guard = self.root / "controlled-open"
        guard.write_text("#!" + sys.executable + "\n" + "import os, sys\nfrom pathlib import Path\n"
                         + "root = Path(" + repr(str(self.root)) + ").resolve()\n"
                         + "args = sys.argv[1:]\n"
                         + "if any(arg.startswith('multirun://') for arg in args): sys.exit(1)\n"
                         + "if '-a' not in args: sys.exit(90)\n"
                         + "app = Path(args[args.index('-a') + 1]).resolve()\n"
                         + "if not app.is_relative_to(root) or app.suffix != '.app': sys.exit(91)\n"
                         + "os.execv('/usr/bin/open', ['open'] + args)\n")
        guard.chmod(0o700)
        script = Path(self.profile_command("launcher", entry["id"], str(guard)))
        old_bundle = self.runtime(entry)
        renamed = old_bundle.with_name("运行时已改名.app")
        old_bundle.rename(renamed)
        fallback_env = self.clean_environment()
        fallback_env.update(CLAUDE_CONFIG_DIR="wrong", CODEX_HOME="wrong", OPENAI_API_KEY="wrong")
        child = self.spawn(script, environment=fallback_env)
        self.check("执行生产启动器脚本的备用路径", child.wait(timeout=10) == 0)
        row = self.wait(lambda: next((row for row in reversed(self.records()) if self.owned(row["pid"])
                                     and row["userDataDir"] == entry["dataDirectory"]), None), "等待启动器打开对应配置")
        self.verify_launch(entry, row["pid"])
        self.check("启动器运行时查找改名后的副本，链接没有交给系统", Path(row["bundlePath"]).resolve() == renamed.resolve())
        self.quit(entry, row["pid"])

    def profile_command(self, *arguments):
        result = subprocess.run([str(self.profile_actions), *arguments], env=self.env, capture_output=True, text=True, timeout=15)
        if result.returncode:
            raise RuntimeError("导入测试工具失败：" + result.stderr.strip())
        return result.stdout.strip()

    def profile_commands(self, a, b):
        client = a["client"]
        self.command("rename", a["id"], "重命名 A")
        self.command("color", a["id"], "purple")
        first = next(index for index, row in enumerate(self.entries(), 1) if row["client"] == client)
        self.command("move", a["id"], str(first))
        same = [row for row in self.entries() if row["client"] == client]
        self.check(client + " 重命名、改色和指定排序不改变身份或目录", same[0]["id"] == a["id"]
                   and same[0]["name"] == "重命名 A" and same[0]["color"] == 3 and same[0]["dataDirectory"] == a["dataDirectory"])
        self.command("move", a["id"], "down")
        self.command("move", a["id"], "up")
        default = next(row for row in same if row["origin"] == "system")
        self.command("rename", client + "/default", "日常")
        self.command("color", client + "/default", "蓝")
        self.check(client + " 默认配置可改名改色且 default 选择器仍可用", self.entry(default["id"])["name"] == "日常"
                   and self.entry(default["id"])["color"] == 1)
        home = str(self.root / "profiles" / a["folder"] / "home")
        self.check(client + " path 返回数据和设置目录", self.command("path", a["id"]).stdout.strip() == a["dataDirectory"]
                   and Path(self.command("path", a["id"], "--home").stdout.strip()).resolve() == Path(home).resolve())
        self.check(client + " 默认 path 使用隔离用户目录", Path(self.command("path", client + "/default", "--home").stdout.strip())
                    .resolve() == (self.root / "user" / (".claude" if client == "claude" else ".codex")).resolve())
        self.check("version 命令有结果", bool(self.command("version").stdout.strip()))
        # 三个假 Codex 没有窗口，前两个各等满 10 秒才放行。
        opened = json.loads(self.command("open", "--all", client, "--json", timeout=45 if client == "codex" else 25).stdout)
        self.check(client + " 全部打开包含默认配置并返回完整 JSON", len(opened) == len(same)
                   and all(row["pid"] and row["dataDirectory"] and row["homeDirectory"] and row["applicationPath"] for row in opened))
        refused = self.command("remove", a["id"], success=False)
        self.check(client + " 运行中不能从列表移除", refused.returncode != 0 and self.entry(a["id"])["state"] == "running")
        self.command("quit", "--all", client)
        self.check(client + " 全部退出包含默认配置", all(row["state"] == "stopped" for row in self.entries() if row["client"] == client))
        self.command("remove", a["id"])
        marker = self.root / "profiles" / a["folder"] / "removed.json"
        metadata = json.loads(marker.read_text())
        self.check(client + " 移除保留目录并记录名称和颜色", metadata == {"name": "重命名 A", "color": 3})
        candidates = json.loads(self.profile_command("scan"))
        recovered = next(row for row in candidates if row.get("recoveredID") == a["id"])
        restored = self.profile_command("import", recovered["id"])
        self.check(client + " 找回后身份和目录保持不变", restored == a["id"] and self.entry(a["id"])["origin"] == "managed"
                   and self.entry(a["id"])["dataDirectory"] == a["dataDirectory"] and not marker.exists())
        deleted = self.add(client, "删除测试")
        declined = self.command("delete", deleted["id"], success=False)
        self.check(client + " 非终端删除必须明确确认", declined.returncode != 0 and self.entry(deleted["id"])["name"] == "删除测试")
        self.command("delete", deleted["id"], "--yes")
        self.check(client + " 删除使用隔离废纸篓", not any(row["id"] == deleted["id"] for row in self.entries())
                   and any((self.root / "Trash").iterdir()))
        return self.entry(a["id"]), self.entry(b["id"])

    def terminal_commands(self, entry):
        client = entry["client"]
        bin_dir = self.root / "bin"
        bin_dir.mkdir(exist_ok=True)
        executable = bin_dir / client
        executable.write_text("#!" + sys.executable + "\nimport json, os, sys\n"
                              "print(json.dumps({'argv':sys.argv[1:],'custom':os.environ.get('MR_TERMINAL_TEST'),"
                              "'home':os.environ.get('" + ("CLAUDE_CONFIG_DIR" if client == "claude" else "CODEX_HOME") + "'),"
                              "'bedrock':os.environ.get('CLAUDE_CODE_USE_BEDROCK'),'token':os.environ.get('CODEX_ACCESS_TOKEN')}))\n"
                              "sys.exit(37)\n")
        executable.chmod(0o700)
        previous = dict(self.env)
        self.env.update(PATH=str(bin_dir) + ":" + self.env.get("PATH", "/usr/bin:/bin"), MR_TERMINAL_TEST="保留自定义环境",
                        CLAUDE_CODE_USE_BEDROCK="E2E_DO_NOT_INHERIT", CODEX_ACCESS_TOKEN="E2E_DO_NOT_INHERIT")
        try:
            exports = self.command("env", entry["id"]).stdout
            self.check(client + " env 明确输出 unset 和 export", exports.startswith("unset ")
                       and "CODEX_ACCESS_TOKEN" in exports.splitlines()[0] and "export MR_TERMINAL_TEST=" not in exports)
            result = self.command("code", entry["id"], "--test-argument", "带 空格", success=False)
            row = json.loads(result.stdout)
            self.check(client + " code 透传参数、环境和退出码且清掉账号变量", result.returncode == 37
                       and row["argv"] == ["--test-argument", "带 空格"] and row["custom"] == "保留自定义环境"
                       and row["bedrock"] is None and row["token"] is None
                       and Path(row["home"]).resolve() == (self.root / "profiles" / entry["folder"] / "home").resolve())
        finally:
            self.env = previous

    def runtime(self, entry):
        directory = self.root / "support/Runtimes.noindex" / entry["id"]
        return next(path for path in directory.iterdir() if path.suffix == ".app" and not path.name.startswith("."))

    @staticmethod
    def icon_contents(bundle):
        return (bundle / "Icon\r/..namedfork/rsrc").read_bytes()

    def external_instance(self, entry):
        bundle = self.runtime(entry)
        child = self.spawn(bundle / "Contents/MacOS/FakeClient", ["--user-data-dir=" + entry["dataDirectory"]], self.clean_environment(entry))
        self.record(child.pid)
        self.wait(lambda: self.entry(entry["id"])["pid"] == child.pid, "等待外部实例进入系统应用列表")
        self.check(entry["client"] + " 识别不经 LaunchServices 启动的实例", self.open(entry) == child.pid)
        self.quit(entry, child.pid)
        self.check(entry["client"] + " 能退出外部启动的实例", child.wait(timeout=8) == 0)

    def bare_without_manager(self, a, b):
        child = self.spawn(self.runtime(a) / "Contents/MacOS/FakeClient", environment=self.clean_environment())
        self.record(child.pid)
        pb = self.open(b)
        self.check(a["client"] + " 命令行打开 B 不会关掉裸副本 A", self.owned(child.pid))
        self.quit(b, pb)
        self.stop_owned(child.pid)

    def upgrade(self, entry):
        app = self.apps[entry["client"]]
        path = app / "Contents/Info.plist"
        info = plistlib.loads(path.read_bytes())
        info.update(CFBundleShortVersionString="2.0", CFBundleVersion="2")
        # 系统不为后台应用发启动和退出通知；真实客户端是普通应用，后面的场景要和它一致。
        info.pop("LSUIElement", None)
        path.write_bytes(plistlib.dumps(info))
        self.sign(app)
        pid = self.open(entry)
        row = self.verify_launch(entry, pid)
        self.check(entry["client"] + " 官方升级后重建副本", row["version"] == "2.0")
        self.quit(entry, pid)

    def start_manager(self, environment=None):
        self.manager = self.spawn(MANAGER, environment=environment)

        def ready():
            path = self.root / "support/manager.lock"
            if not path.exists():
                return False
            with path.open("r+") as file:
                try:
                    fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    fcntl.flock(file, fcntl.LOCK_UN)
                    return False
                except BlockingIOError:
                    return True

        # 先让它自己拿到锁，免得这里的探测抢在它前面。
        time.sleep(1)
        self.wait(ready, "等待 MultiRun 取得临时 manager.lock")

    def restart_manager(self, environment=None):
        self.check("重新启动前 MultiRun 正常退出", self.quit_manager())
        self.start_manager(environment)

    def correction_with_manager(self, entry, default_pid=None):
        previous = {row["pid"] for row in self.records()}
        bundle = self.runtime(entry)
        subprocess.run(["/usr/bin/open", "-n", str(bundle)], env=self.clean_environment(), check=True, timeout=10)

        def corrected():
            return next((row for row in self.records() if row["pid"] not in previous and row["userDataDir"] == entry["dataDirectory"]), None)

        row = self.wait(corrected, "等待应用纠正裸副本")
        bare = [item for item in self.records() if item["pid"] not in previous and item["userDataDir"] is None and Path(item["bundlePath"]).resolve() == bundle]
        client = entry["client"]
        self.check(client + " 应用运行时确实启动过裸副本", bool(bare))
        if default_pid is not None:
            self.check(client + " 裸副本因默认数据目录被占用而自行退出", all(item.get("singleInstanceRejected") for item in bare))
        self.wait(lambda: all(not self.owned(item["pid"]) for item in bare), "等待裸副本退出")
        self.check(client + " 应用将裸副本重开到正确配置", self.owned(row["pid"]) and self.manager.poll() is None)
        self.verify_launch(entry, row["pid"])
        if default_pid is not None:
            default = next(item for item in self.entries() if item["client"] == client and item["origin"] == "system")
            self.check(client + " 默认实例 PID 不变", default["pid"] == default_pid and self.owned(default_pid))
        self.quit(entry, row["pid"])

    def correction_with_default(self, entry):
        client = entry["client"]
        default = next(row for row in self.entries() if row["client"] == client and row["origin"] == "system")
        pd = self.open(default)
        try:
            pid = self.open(entry)
            self.verify_launch(entry, pid)
            previous = {row["pid"] for row in self.records()}
            self.quit(entry, pid)
            time.sleep(6)
            self.check(client + " 分身正常退出后不会自行重开", self.entry(entry["id"])["state"] == "stopped"
                       and not any(row["pid"] not in previous and row["userDataDir"] == entry["dataDirectory"] for row in self.records()))
            self.correction_with_manager(entry, default_pid=pd)
        finally:
            self.quit(default, pd)

    def visible_windows(self):
        return int(self.profile_command("windows", str(self.manager.pid)))

    def integrated_services(self):
        settings = self.root / "support/settings.json"
        values = json.loads(settings.read_text()) if settings.exists() else {}
        values.update(launcherApps=True, updateMode="off")
        settings.write_text(json.dumps(values))
        self.check("MULTIRUN_QUIET 启动后没有可见窗口", self.visible_windows() == 0)
        self.profile_command("control", "show")
        self.wait(lambda: self.visible_windows() == 1, "等待 show 打开桌面窗口", timeout=5)
        self.check("show 之后有一个可见窗口", True)
        self.wait(lambda: any((self.root / "Applications").glob("*.app")), "等待应用读取设置并生成启动器")
        calls_file = self.root / "system-calls.jsonl"
        def calls():
            return [json.loads(line) for line in calls_file.read_text().splitlines()] if calls_file.exists() else []
        self.check("隔离日志含启动器登记和程序坞读取", any(row["name"] == "launcher.register" for row in calls())
                   and any(row["name"] == "dock.read" for row in calls()))
        installed = list((self.root / "Applications").glob("*.app"))
        ids = {plistlib.loads((app / "Contents/Info.plist").read_bytes())["MRProfileID"] for app in installed}
        self.check("应用设置生成每个配置的启动器文件", ids == {row["id"] for row in self.entries()})
        reply = self.command("update", "--check", success=False)
        self.check("没有内置公钥时 update --check 明确失败", reply.returncode != 0 and "公钥" in reply.stderr and "下载页" in reply.stderr)

    def launch_shows_window(self):
        environment = {key: value for key, value in self.env.items() if key != "MULTIRUN_QUIET"}
        self.restart_manager(environment)
        self.wait(lambda: self.visible_windows() == 1, "等待启动时打开桌面窗口", timeout=10)
        self.check("不带 MULTIRUN_QUIET 启动时显示桌面窗口", True)

    def second_launch_and_control(self):
        # 换一个还没开过窗口的实例，之后出现的窗口只能是第二次启动打开的。
        self.restart_manager()
        self.check("第二次启动之前没有可见窗口", self.visible_windows() == 0)
        log = self.root / "Logs/MultiRun.log"
        before = log.read_text().count("收到显示窗口的控制请求") if log.exists() else 0

        def opened():
            # 应用可能还没开始接收请求，这时再启动一次。
            duplicate = self.spawn(MANAGER)
            if duplicate.wait(timeout=5) != 0:
                raise RuntimeError("第二次启动没有正常退出。")
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                if self.visible_windows() == 1:
                    return True
                time.sleep(0.15)
            return False

        self.wait(opened, "等待第二次启动打开桌面窗口", timeout=20)
        self.check("第二次启动会退出，并让已有应用显示桌面窗口", self.manager.poll() is None)
        self.profile_command("control", "show")
        self.wait(lambda: log.exists() and log.read_text().count("收到显示窗口的控制请求") >= before + 2,
                  "等待现有应用处理控制请求和第二次启动", timeout=5)
        self.check("show 控制请求收到回复", True)

    def quit_manager(self):
        if (not self.manager or self.manager not in self.children or self.manager.poll() is not None
                or process_path(self.manager.pid) != MANAGER.resolve()):
            raise RuntimeError("无法确认脚本启动的 MultiRun，已拒绝退出请求。")
        started = time.monotonic()
        subprocess.run([str(self.terminator), str(self.manager.pid), str(MANAGER.resolve())], check=True, timeout=5)
        status = self.manager.wait(timeout=max(0.01, 5 - (time.monotonic() - started)))
        return status == 0 and time.monotonic() - started <= 5

    def cleanup(self):
        errors = []
        if self.manager and self.manager.poll() is None:
            try:
                if not self.quit_manager():
                    errors.append("测试 MultiRun 未在 5 秒内正常退出。")
            except Exception as error:
                errors.append("测试 MultiRun 正常退出失败：" + str(error))
                # 正常退出已经记为失败；仅强制清理路径仍相符的本轮子进程。
                if (self.manager in self.children and self.manager.poll() is None
                        and process_path(self.manager.pid) == MANAGER.resolve()):
                    self.manager.kill()
                    self.manager.wait(timeout=5)
        output = subprocess.run(["/bin/ps", "-axo", "pid="], capture_output=True, text=True, check=True).stdout
        for value in output.split():
            try:
                pid = int(value)
                if self.owned(pid):
                    self.stop_owned(pid, force=True)
            except ProcessLookupError:
                pass
            except Exception as error:
                errors.append(str(error))
        for app in sorted(self.root.rglob("*.app"), key=lambda path: len(path.parts), reverse=True):
            # 未登记的临时 App 也会返回非零，注销仅尽力执行。
            subprocess.run([LSREGISTER, "-u", str(app)], capture_output=True, text=True)
        output = subprocess.run(["/bin/ps", "-axo", "pid="], capture_output=True, text=True, check=True).stdout
        if any(self.owned(int(value)) for value in output.split()) or (self.manager and self.manager.poll() is None):
            errors.append("仍有临时客户端存活，目录已保留：" + str(self.root))
        else:
            shutil.rmtree(self.root)
        return errors


def main():
    harness = Harness()
    def interrupted(_number, _frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupted)
    result = 0
    try:
        harness.prepare()
        pairs = {client: harness.coexistence(client) for client in ("claude", "codex")}
        for client, (a, b) in list(pairs.items()):
            a, b = harness.profile_commands(a, b)
            pairs[client] = (a, b)
            harness.terminal_commands(a)
            harness.account_features(a)
            harness.imported_alias(client)
            harness.launcher_fallback(a)
            harness.external_instance(a)
            harness.bare_without_manager(a, b)
            harness.upgrade(a)
        harness.start_manager()
        for a, b in pairs.values():
            harness.correction_with_manager(a)
        # 只在单实例场景启用，避免改变之前各场景的启动行为。
        single_instance = harness.log.parent / "single-instance"
        single_instance.touch()
        try:
            for a, b in pairs.values():
                harness.correction_with_default(b)
        finally:
            single_instance.unlink()
        harness.integrated_services()
        harness.english_commands()
        harness.launch_shows_window()
        harness.second_launch_and_control()
        harness.check("MultiRun 经 terminateLater 正常退出且不超过 5 秒", harness.quit_manager())
    except KeyboardInterrupt:
        harness.failed += 1
        print("失败：用户中断测试", flush=True)
        result = 130
    except Exception as error:
        if not isinstance(error, AssertionError):
            harness.failed += 1
            print("失败：" + str(error), flush=True)
        result = 1
    finally:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        try:
            errors = harness.cleanup()
            if errors:
                harness.failed += len(errors)
                print("清理失败：" + "；".join(errors), flush=True)
                result = result or 1
            else:
                harness.passed += 1
                print("通过：已清理临时进程、LaunchServices 登记和目录", flush=True)
        except Exception as error:
            harness.failed += 1
            print("清理失败：" + str(error), flush=True)
            result = result or 1
        print(f"汇总：{harness.passed} 项通过，{harness.failed} 项失败。", flush=True)
    return result


if __name__ == "__main__":
    sys.exit(main())
