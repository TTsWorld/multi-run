#!/usr/bin/env python3
"""本机发布包的签名、替换、重新启动和回滚验收。"""
import argparse
import base64
import functools
import http.server
import json
import plistlib
import os
import signal
import re
import shutil
import subprocess
import threading
import time
from pathlib import Path

from support import Checker, CLI, clean_env, fake_clients, finish, front, install_signals, open_app, pids_at, process_arguments, processes, run, stop_owned, temporary_root, tool, wait, windows

# 模拟启动后不确认、也不响应 TERM 的新版本。
HANG = """#!/bin/sh
folder=$(/bin/ls -d "$MULTIRUN_HOME"/support/Updates/*/ | /usr/bin/head -1)
second=$(TZ=UTC0 LC_ALL=C /bin/date -j -f '%a %b %e %T %Y' "$(TZ=UTC0 LC_ALL=C /bin/ps -o lstart= -p $$)" +%s)
printf '%s|%s' "$$" "$second" > "$folder/launching"
echo "$$" > "$MULTIRUN_HOME/hung.pid"
trap '' TERM
while :; do /bin/sleep 1; done
"""


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def version(app):
    try:
        return plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    except FileNotFoundError:
        return ""


class Flow:
    def __init__(self, args, root, checker, case):
        self.args = args
        self.root = root
        self.check = checker.require
        self.app = root / "Apps/MultiRun.app"
        self.exe = self.app / "Contents/MacOS/MultiRun"
        self.old = version(args.old)
        match = re.fullmatch(r"MultiRun-([0-9]+(?:\.[0-9]+){0,3}(?:-[A-Za-z0-9.-]+)?)\.zip", args.zip.name)
        if not self.old or not match:
            raise ValueError(f"旧应用或发布包版本无效：{self.old!r}，{args.zip.name}")
        self.new = match.group(1)
        numbers = self.new.split("-")[0].split(".")
        numbers[-1] = str(int(numbers[-1]) + 1)
        self.broken = ".".join(numbers)
        self.www = root / "www"
        self.www.mkdir()
        self.env = clean_env(root)
        self.env.update(MULTIRUN_LANGUAGE="zh-Hans", MULTIRUN_UPDATE_KEY=args.public_key.read_text().strip())
        if case != "window":
            self.env["MULTIRUN_QUIET"] = "1"
        fake_clients(root, args.old, self.env)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(self.www)))
        self.base = f"http://127.0.0.1:{self.server.server_port}"
        self.env["MULTIRUN_UPDATE_FEED"] = self.base + "/latest"
        self.cli = CLI(self.app, self.env)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def publish(self, ver, archive, signature):
        name = f"MultiRun-{ver}.zip"
        shutil.copy2(archive, self.www / name)
        (self.www / (name + ".sig")).write_text(signature)
        assets = [{"name": n, "browser_download_url": self.base + "/" + n,
                   "size": (self.www / n).stat().st_size} for n in (name, name + ".sig")]
        (self.www / "latest").write_text(json.dumps({"tag_name": "v" + ver, "body": "测试说明",
                                                     "draft": False, "prerelease": False, "assets": assets}))

    def pids(self):
        return pids_at(self.exe)

    def updates(self):
        directory = self.root / "support/Updates"
        return sorted(p.name for p in directory.iterdir()) if directory.exists() else []

    def install(self):
        shutil.rmtree(self.app, ignore_errors=True)
        self.app.parent.mkdir(exist_ok=True)
        run("/usr/bin/ditto", self.args.old, self.app)
        self.check("安装旧版本", version(self.app) == self.old, version(self.app))

    def start(self, visible=False):
        if visible:
            open_app(self.app, self.env, new=True)
        else:
            with (self.root / "manager-output.log").open("ab") as log:
                child = subprocess.Popen([str(self.exe)], env=self.env, stdout=log, stderr=log)
            threading.Thread(target=child.wait, daemon=True).start()
        wait(self.pids, "等待旧版本启动")
        # 更新请求只有在应用启动完成后才会被受理。
        wait(lambda: any(tool("ready", pid) == "yes" for pid in self.pids()), "等待管理进程完成启动", actual=self.pids)
        # 系统报告启动完成时，应用还在登记接收请求。
        time.sleep(1)
        return self.pids()

    def first_update(self):
        # 应用刚启动时可能还没登记好接收请求，只有这第一次请求允许重发。
        for attempt in range(3):
            result = self.cli("update", success=False)
            if result.returncode == 0:
                return
            if "没有回复" not in result.stderr:
                break
            print(f"  应用还没开始接收请求，重发（第 {attempt + 1} 次）", flush=True)
        self.check("应用接受更新请求", False, result.stderr.strip())

    def replaced(self, expected, before):
        wait(lambda: version(self.app) == expected and self.pids() and self.pids() != before,
             f"等待替换和重启，目标 {expected}", 75, actual=lambda: (version(self.app), self.pids()))
        pids = self.pids()
        self.check("替换并重启", version(self.app) == expected and pids != before, (version(self.app), pids, before))
        wait(lambda: not self.updates(), "等待更新暂存清理", 45, actual=self.updates)
        from support import process_path
        old_alive = [pid for pid in before if process_path(pid) is not None]
        self.check("只有一个实例且清掉旧版本", len(self.pids()) == 1 and not old_alive and not self.updates(),
                   (self.pids(), old_alive, self.updates()))
        sign = run("codesign", "--verify", "--deep", "--strict", self.app, success=False)
        self.check("代码签名完好", sign.returncode == 0, sign.stderr)

    def normal(self):
        self.install()
        self.publish(self.new, self.args.zip, base64.b64encode(bytes(64)).decode())
        before = self.start()
        latest = self.cli("update", "--check").stdout
        self.check("命令行能查到新版本", self.new in latest, latest)
        self.first_update()
        log = self.root / "Logs/MultiRun.log"
        reason = "更新包签名不正确"
        wait(lambda: log.exists() and reason in log.read_text(), "等待签名错误日志", 60,
             actual=lambda: log.read_text() if log.exists() else "没有日志")
        self.check("签名错误时不替换、继续运行且无暂存", version(self.app) == self.old and self.pids() == before and not self.updates(),
                   (version(self.app), self.pids(), self.updates()))
        self.publish(self.new, self.args.zip, self.args.sig.read_text())
        self.cli("update")
        self.replaced(self.new, before)

    def rollback(self, hung):
        self.install()
        broken = self.root / "broken/MultiRun.app"
        broken.parent.mkdir()
        run("/usr/bin/ditto", self.args.old, broken)
        plist = broken / "Contents/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info["CFBundleShortVersionString"] = self.broken
        plist.write_bytes(plistlib.dumps(info))
        (broken / "Contents/MacOS/MultiRun").write_text(HANG if hung else "#!/bin/sh\nexit 1\n")
        run("codesign", "--force", "--sign", "-", broken)
        archive = self.root / "broken.zip"
        run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--keepParent", broken, archive)
        sig = self.root / "broken.sig"
        signer = ["swift", self.args.signer] if self.args.signer.suffix == ".swift" else [self.args.signer]
        run(*signer, "sign", self.args.key, archive, sig)
        self.publish(self.broken, archive, sig.read_text())
        before = self.start()
        bystander = subprocess.Popen(["/bin/sleep", "180"]) if hung else None
        try:
            self.first_update()
            wait(lambda: version(self.app) == self.broken, "等待坏版本换上", 45, actual=lambda: version(self.app))
            self.check("坏版本先被换上", version(self.app) == self.broken, version(self.app))
            if hung:
                marker = self.root / "hung.pid"
                wait(marker.exists, "等待卡住的新版本登记", 45)
                hung_pid = int(marker.read_text())
            self.replaced(self.old, before)
            log = self.root / "support/update-recovery.log"
            message = log.read_text() if log.exists() else ""
            self.check("日志写明未确认启动并已还原", "新版本未在 30 秒内确认启动" in message and "已恢复上一个版本" in message, message)
            if hung:
                from support import process_path
                self.check("卡住的新版本被结束", process_path(hung_pid) is None, hung_pid)
                self.check("不相干的进程不受影响", bystander.poll() is None, bystander.poll())
        finally:
            if bystander:
                bystander.terminate()
                bystander.wait()

    def window(self):
        self.install()
        self.publish(self.new, self.args.zip, self.args.sig.read_text())
        before = self.start(visible=True)
        wait(lambda: windows(before) and front() in before, "等待前台窗口")
        self.check("窗口开着且在最前面", front() in before and windows(before), (front(), windows(before)))
        self.first_update()
        def prepared():
            candidates = (self.root / "support/Updates").glob("*/unpacked/MultiRun.app")
            return any(version(app) == self.new and run("codesign", "--verify", "--deep", "--strict", app, success=False).returncode == 0
                       for app in candidates)
        wait(prepared, "等待更新包准备完成", 60, actual=lambda: (version(self.app), self.pids(), self.updates()))
        # 持续观察待重启状态，防止只在下载期间检查。
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if version(self.app) != self.old or self.pids() != before or front() not in before:
                break
            time.sleep(0.15)
        self.check("正在使用窗口时不重启", version(self.app) == self.old and self.pids() == before and front() in before,
                   (version(self.app), self.pids(), front()))
        run("/usr/bin/open", "-a", "Finder")
        other = wait(lambda: front() if front() not in before else None, "等待切换前台")
        self.replaced(self.new, before)
        wait(lambda: windows(self.pids()), "等待窗口恢复")
        self.check("窗口恢复且没有抢焦点", bool(windows(self.pids())) and front() == other, (windows(self.pids()), front(), other))



def stop_update_helpers(root):
    # 更新看守脚本是 /bin/sh 进程，路径检查应针对明确的脚本参数。
    updates = root / "support/Updates"
    executable = root / "Apps/MultiRun.app/Contents/MacOS/MultiRun"

    def helpers():
        found = []
        for pid, _, command in processes():
            if str(root) not in command:
                continue
            argv, _ = process_arguments(pid)
            if len(argv) < 2 or Path(argv[0]).name != "sh":
                continue
            script = Path(argv[1])
            if script == executable or (script.name == "restart.sh" and script.parent.parent == updates):
                found.append(pid)
        return found

    for sig in (signal.SIGTERM, signal.SIGKILL):
        for pid in helpers():
            if pid in helpers():
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
        try:
            wait(lambda: not helpers(), "等待更新看守结束", 3, actual=helpers)
            return
        except TimeoutError:
            pass
    raise RuntimeError(f"更新看守仍在运行：{helpers()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("old", "zip", "sig", "key", "public-key", "signer"):
        parser.add_argument("--" + flag, type=Path, required=True)
    parser.add_argument("--case", choices=("normal", "rollback", "hang", "window", "all"), default="all")
    args = parser.parse_args()
    install_signals()
    total = Checker()
    cases = {"normal": ("normal",), "rollback": ("rollback",), "hang": ("hang",), "window": ("window",),
             "all": ("normal", "rollback", "hang", "window")}
    for case in cases[args.case]:
        root = temporary_root()
        checker = Checker()
        flow = None
        try:
            flow = Flow(args, root, checker, case)
            if case in ("rollback", "hang"):
                flow.rollback(case == "hang")
            else:
                getattr(flow, case)()
        except KeyboardInterrupt:
            checker.check("验收被中断", False, case)
            raise
        except Exception as error:
            checker.error(error)
        finally:
            if flow:
                flow.server.shutdown()
                flow.server.server_close()
            try:
                stop_update_helpers(root)
                stop_owned(root)
                stop_update_helpers(root)
            except Exception as error:
                checker.error(error)
            finish(root, checker)
            total.passed += checker.passed
            total.failed += checker.failed
            checker.summary(case)
    return total.summary()


if __name__ == "__main__":
    raise SystemExit(main())
