#!/usr/bin/env python3
"""真实窗口和事件验收，每段使用独立的应用副本和假客户端。"""
import argparse
import json
import os
import plistlib
import shutil
import signal
import time
from pathlib import Path

from support import Checker, CLI, MARKER, clean_env, fake_clients, finish, front, install_signals, open_app, pids_at, process_path, file_listing, run, temporary_root, tool, wait


class Desktop:
    def __init__(self, source, root, checker, part):
        self.root = root
        self.check = checker.require
        self.app = root / "MultiRun.app"
        self.exe = self.app / "Contents/MacOS/MultiRun"
        shutil.copytree(source, self.app, symlinks=True)
        info = self.app / "Contents/Info.plist"
        plist = plistlib.loads(info.read_bytes())
        plist["CFBundleIdentifier"] = "dev.multirun.probe." + root.name
        plist.pop("CFBundleURLTypes", None)
        plist.pop("MRUpdatePublicKey", None)
        info.write_bytes(plistlib.dumps(plist))
        run("codesign", "--force", "--sign", "-", self.app)
        self.env = clean_env(root)
        # 隔离路径直接决定应用的 userHome；语言重启时不能继续用环境变量覆盖新选择。
        if part == "language":
            (root / "language").write_text("zh-Hans")
        else:
            self.env["MULTIRUN_LANGUAGE"] = "zh-Hans"
        fake_clients(root, self.app, self.env)
        (root / "probe").touch()
        self.cli = CLI(self.app, self.env)
        self.sequence = 0

    def clear_probe(self):
        for name in ("probe.in", "probe.out"):
            (self.root / name).unlink(missing_ok=True)
        self.sequence = 0

    def send(self, *arguments, timeout=15):
        self.sequence += 1
        identifier = str(self.sequence)
        with (self.root / "probe.in").open("a") as stream:
            stream.write("\t".join((identifier, *arguments)) + "\n")

        def response():
            path = self.root / "probe.out"
            if path.exists():
                for line in path.read_text().splitlines():
                    if line.startswith(MARKER + "\t"):
                        continue
                    try:
                        record = json.loads(line)
                    except ValueError:
                        continue
                    if record.get("id") == identifier:
                        return record
            return None

        record = wait(response, f"探针没有回应：{arguments}", timeout)
        if "error" in record:
            raise RuntimeError(f"探针指令 {arguments} 失败：{record['error']}")
        return record["value"]

    def state(self):
        return self.send("state")

    def state_check(self, name, predicate, timeout=12):
        latest = {}

        def sample():
            nonlocal latest
            latest = self.state()
            return predicate(latest)

        try:
            wait(sample, name, timeout)
        except TimeoutError:
            pass
        self.check(name, predicate(latest), latest)
        return latest

    def pids(self):
        return pids_at(self.exe)

    def start(self, *args, login=False, url=None):
        self.clear_probe()
        if login:
            tool("login-launch", self.app, env=self.env)
        elif url:
            open_app(self.app, self.env, "-g", new=True, url=url)
        else:
            open_app(self.app, self.env, *args, new=True)
        self.ready()
        if not (args or login or url):
            # 快捷键只送给主窗口，窗口还没拿到焦点时按键会落空。
            wait(lambda: self.state()["key"] == "main", "等待主窗口拿到焦点", actual=self.state)

    def ready(self):
        def started():
            output = self.root / "probe.out"
            if not output.exists():
                return False
            lines = output.read_text().splitlines()
            return bool(lines) and any(lines[0] == f"{MARKER}\t{pid}" for pid in self.pids())
        wait(started, "等待新进程的探针启动", actual=self.pids)
        return self.state()

    def stop(self):
        for pid in self.pids():
            if pid in self.pids():
                os.kill(pid, signal.SIGTERM)
        wait(lambda: not self.pids(), "等待 MultiRun 退出")

    def key(self, key, command=False):
        self.send("key", key, "cmd" if command else "")

    def click(self, label, kind="left"):
        self.ax_check(label, record=False)
        self.send("click", label, kind)

    def menu(self, name, choice=None, kind="right"):
        self.ax_check(name, record=False)
        args = ("menu", name, kind)
        return self.send(*(args + (choice,) if choice else args))

    def sheet(self, name):
        return self.state_check("显示弹窗 " + name, lambda s: name in s["sheet"] and s["sheetAttached"])

    def closed(self):
        return self.state_check("弹窗关闭", lambda s: not s["sheet"] and not s["sheetAttached"])

    def names(self, state):
        return [p["name"] for p in state["profiles"]]

    def status(self, state, name):
        return next((p["state"] for p in state["profiles"] if p["name"] == name), None)

    def running(self, name):
        return self.state_check(name + " 运行中", lambda s: self.status(s, name) == "running", 25)

    def catalog(self):
        return (self.root / "support/profiles.json").read_bytes()

    def alert(self, title=None, fill=None):
        if title is None:
            return wait(lambda: (a if (a := self.send("alert")).get("present") else None), "等待确认框")
        return self.send("alert", *((title, fill) if fill is not None else (title,)))

    def activate(self):
        self.send("activate")
        self.state_check("MultiRun 在前台", lambda s: s["active"])

    def finder(self):
        run("/usr/bin/open", "-a", "Finder")
        return wait(lambda: (pid if (pid := front()) not in self.pids() and pid else None), "等待切到其他应用")

    def quit_ui(self, *command):
        try:
            self.send(*command, timeout=3)
        except TimeoutError:
            if self.pids():
                raise
        wait(lambda: not self.pids(), "等待 MultiRun 退出", 15)

    def ax(self):
        return self.send("ax")

    def ax_check(self, label, record=True):
        actual = []

        def sample():
            nonlocal actual
            actual = self.ax()
            return any(label in line for line in actual)

        try:
            wait(sample, "等待界面文字 " + label, 8)
        except TimeoutError:
            pass
        if record:
            self.check("界面显示 " + label, any(label in line for line in actual), actual)
        elif not any(label in line for line in actual):
            raise RuntimeError(f"界面找不到 {label}，实际值：{actual}")


def window(d):
    d.start()
    d.state_check("窗口显示、激活且有程序坞图标", lambda s: s["visible"] and s["active"] and s["policy"] == 0 and s["key"] == "main")
    pid = d.pids()
    d.key("w", True)
    d.state_check("⌘W 关闭窗口", lambda s: not s["visible"])
    d.check("应用仍在运行", d.pids() == pid, d.pids())
    open_app(d.app, d.env)
    d.state_check("再次打开后窗口回来", lambda s: s["visible"] and s["active"])
    d.check("仍是同一进程", d.pids() == pid, d.pids())
    for key, flag in (("m", "mini"), ("h", "hidden")):
        d.key(key, True)
        d.state_check("窗口状态 " + flag, lambda s: s[flag])
        open_app(d.app, d.env)
        d.state_check("窗口还原", lambda s: s["visible"] and not s[flag])
    d.key("w", True)
    d.state_check("窗口已关闭", lambda s: not s["visible"] and not s["panel"])
    before = d.finder()
    d.send("report", "测试提示")
    d.state_check("提示显示窗口但不抢焦点", lambda s: s["visible"] and not s["active"] and front() == before)


def create(d):
    d.start()
    d.key("n", True)
    d.sheet("newProfile")
    wait(lambda: d.send("field") is not None, "等待输入焦点", actual=lambda: d.state())
    field = d.send("field")
    d.check("新建输入框有焦点", field == "", field)
    d.send("type", "工作")
    d.key("a", True)
    d.key("x", True)
    wait(lambda: d.send("field") == "", "等待剪切")
    d.key("v", True)
    field = wait(lambda: d.send("field"), "等待粘贴")
    d.check("⌘A、⌘X、⌘V 有效", field == "工作", field)
    d.key("return")
    d.state_check("回车创建", lambda s: not s["sheet"] and "claude/工作" in d.names(s))
    d.cli("add", "claude", "个人")
    d.state_check("命令行新建后出现在窗口", lambda s: "claude/个人" in d.names(s), 5)
    d.click("打开 工作")
    d.running("claude/工作")
    a = d.cli.entry("claude", "工作")["pid"]
    d.check("打开后有真实客户端进程", isinstance(a, int) and process_path(a) is not None, a)
    d.activate()
    d.click("切换到 工作")
    d.running("claude/工作")
    d.check("切换仍是原进程", d.cli.entry("claude", "工作")["pid"] == a, d.cli.entry("claude", "工作")["pid"])
    d.activate()
    d.click("个人", "double")
    d.running("claude/个人")
    b = d.cli.entry("claude", "个人")["pid"]
    d.check("双击后另一个客户端进程存在", isinstance(b, int) and b != a and process_path(b) is not None, (a, b))
    d.activate()
    d.click("退出 工作")
    d.state_check("退出后停止、另一个继续运行", lambda s: d.status(s, "claude/工作") == "stopped" and d.status(s, "claude/个人") == "running", 25)
    d.check("退出一个后另一个进程不变", process_path(a) is None and process_path(b) is not None and d.cli.entry("claude", "个人")["pid"] == b,
            (process_path(a), process_path(b), d.cli.entry("claude", "个人")["pid"]))


def menus(d):
    d.cli("add", "claude", "工作")
    d.cli("group", "create", "claude", "团队")
    d.start()
    expected = ["打开", "在终端打开 Claude Code", "----", "分身设置…", "复制分身…", "----", "删除分身…"]
    for name, kind in (("工作", "right"), ("工作", "control"), ("工作 的更多操作", "left")):
        actual = d.menu(name, kind=kind)
        d.check(f"{kind} 弹出同一个分身菜单", actual == expected, actual)

    def settings(name):
        d.menu(name, "分身设置…")
        d.sheet("profileSettings")

    settings("工作")
    wait(lambda: d.send("selection") == "工作", "等待名称全选", actual=lambda: d.send("selection"))
    selection = d.send("selection")
    d.check("名称有焦点且全选", selection == "工作", selection)
    d.send("type", "公司")
    d.click("紫色")
    d.key("return")
    d.state_check("回车保存名称和颜色", lambda s: not s["sheet"] and any(p["name"] == "claude/公司" and p["color"] == 3 for p in s["profiles"]))
    settings("公司")
    saved = d.catalog()
    d.send("type", "不要保存")
    d.key("esc")
    d.closed()
    d.check("Esc 取消且文件不变", d.catalog() == saved, d.names(d.state()))
    settings("公司")
    d.send("switch", "随 MultiRun 打开")
    d.click("保存")
    d.closed()
    row = d.cli.entry("claude", "公司")
    d.check("开关保存到文件", row.get("opensAtLaunch") is True, row.get("opensAtLaunch"))
    d.menu("公司", "删除分身…")
    alert = d.alert()
    d.check("删除确认框附在窗口上", alert.get("sheet") is True, alert)
    d.key("return")
    # 留出事件处理时间并确认仍是原确认框。
    time.sleep(0.3)
    alert = d.send("alert")
    d.check("回车无反应", alert.get("present") is True, alert)
    d.key("esc")
    d.state_check("Esc 取消删除", lambda s: not s["modal"] and "claude/公司" in d.names(s))
    d.menu("公司", "复制分身…")
    d.alert()
    d.alert("复制", "公司二")
    d.state_check("复制并显示提示", lambda s: "claude/公司二" in d.names(s) and any("已复制为" in n for n in s["notices"]), 25)
    d.menu("公司二", "删除分身…")
    d.alert()
    d.alert("移到废纸篓")
    d.state_check("确认删除后消失", lambda s: "claude/公司二" not in d.names(s), 25)

    pid = d.cli.open("claude/公司")
    d.running("claude/公司")
    d.activate()
    settings("公司")
    before = d.catalog()
    d.send("picker", "分组", "团队")
    d.click("保存")
    alert = d.alert()
    d.check("更改分组确认框附在设置弹窗上", alert.get("onsheet") is True, alert)
    d.alert("取消")
    d.state_check("取消更改后设置弹窗仍在", lambda s: not s["modal"] and "profileSettings" in s["sheet"])
    row = d.cli.entry("claude", "公司")
    d.check("取消后进程和文件均不变", row["pid"] == pid and d.catalog() == before, (row["pid"], d.catalog() == before))
    d.click("保存")
    d.alert()
    d.alert("退出并更改")
    group = json.loads(before)["groups"][0]["id"]
    def changed():
        row = d.cli.entry("claude", "公司")
        return row["state"] == "running" and row["pid"] != pid and row.get("group") == group and process_path(pid) is None
    wait(changed, "等待更改分组并重新打开", 40)
    row = d.cli.entry("claude", "公司")
    d.check("确认后改分组、退出并重新打开", changed(), (pid, row["pid"], row.get("group")))


def pages(d):
    d.cli("add", "claude", "个人")
    pid = d.cli.open("claude/个人")
    d.start()
    d.key(",", True)
    d.state_check("⌘, 打开设置", lambda s: s["title"] == "设置")
    d.send("tall-window")
    d.send("switch", "退出 MultiRun 时一起退出分身")
    settings = d.root / "support/settings.json"
    def quit_setting():
        return json.loads(settings.read_text()).get("quitClientsOnExit") if settings.exists() else None
    wait(lambda: quit_setting() is True, "等待设置落盘", actual=quit_setting)
    d.check("设置文件跟着变", quit_setting() is True, quit_setting())
    d.send("switch", "退出 MultiRun 时一起退出分身")
    wait(lambda: quit_setting() is False, "等待恢复设置", actual=quit_setting)
    d.ax_check("检查更新…", record=False)
    d.send("press", "检查更新…")
    d.state_check("检查更新结果写在页面里，不弹窗", lambda s: bool(s["result"]) and not s["modal"] and s["key"] == "main")
    for title in ("关于", "Claude"):
        d.click(title)
        d.state_check("侧栏切到 " + title, lambda s: s["title"] == title)
    d.click("隐藏边栏")
    d.ax_check("显示边栏")
    d.click("显示边栏")
    d.ax_check("隐藏边栏")
    d.ax_check("关于")
    original = d.root / "user/Library/Application Support/Claude-旧分身"
    original.mkdir(parents=True)
    marker = original / "marker"
    marker.write_text("测试数据")
    original_listing = file_listing(original)
    d.send("mainitem", "文件", "从其他工具导入…")
    d.sheet("imports")
    d.ax_check("旧分身")
    d.click("导入 旧分身")
    d.state_check("导入后出现在列表", lambda s: "claude/旧分身" in d.names(s))
    after = file_listing(original)
    d.check("原目录及内容没有改动", after == original_listing and marker.exists() and marker.read_text() == "测试数据",
            (original_listing, after))
    d.key("esc")
    d.closed()
    d.cli("add", "claude", "临时")
    d.state_check("显示待移除分身", lambda s: "claude/临时" in d.names(s))
    d.menu("临时", "删除分身…")
    d.alert()
    d.alert("只从列表移除，保留数据")
    d.state_check("从列表移除", lambda s: "claude/临时" not in d.names(s))
    d.send("mainitem", "文件", "从其他工具导入…")
    d.ax_check("临时")
    d.click("导入 临时")
    d.state_check("从导入找回", lambda s: "claude/临时" in d.names(s))
    d.key("esc")
    d.closed()
    d.key("n", True)
    d.sheet("newProfile")
    d.quit_ui("key", "q", "cmd")
    row = d.cli.entry("claude", "个人")
    d.check("弹窗开着时 ⌘Q 退出且客户端继续", not d.pids() and row["pid"] == pid, (d.pids(), row["pid"], pid))


def panel(d):
    d.cli("add", "claude", "工作")
    d.cli("add", "codex", "个人")
    d.start()
    d.key("w", True)
    d.state_check("窗口关闭", lambda s: not s["visible"])
    before = d.finder()
    d.send("status")
    d.state_check("面板打开且最前面的应用不变", lambda s: s["panel"] and not s["visible"] and front() == before)
    open_app(d.app, d.env)
    d.state_check("主窗口打开", lambda s: s["visible"])
    # 主窗口拿到焦点后面板会稍晚收起，等它收起再重新打开。
    d.state_check("主窗口拿到焦点后面板收起", lambda s: s["key"] == "main" and not s["panel"])
    d.send("status")
    d.state_check("主窗口和面板同时显示", lambda s: s["panel"] and s["visible"])
    d.click(d.state()["subtitle"])
    d.state_check("点窗口后面板收起", lambda s: s["visible"] and not s["panel"])
    d.send("status")
    d.menu("打开或切换 Codex · 个人", "分身设置…")
    d.state_check("从面板打开窗口并切到 Codex 设置弹窗", lambda s: s["visible"] and s["title"] == "Codex" and "profileSettings" in s["sheet"] and not s["panel"])
    d.send("type", "没保存的")
    d.send("status")
    d.menu("打开或切换 Claude · 工作", "分身设置…")
    d.state_check("换成另一个分身的设置", lambda s: s["title"] == "Claude" and "profileSettings" in s["sheet"] and not s["panel"])
    field = d.send("field")
    d.check("弹窗换成新分身", field == "工作", field)
    d.key("esc")
    d.closed()
    d.check("未保存的改动未落盘", d.cli.entry("codex", "个人")["name"] == "个人", d.names(d.state()))
    d.send("status")
    d.click("打开或切换 Claude · 工作")
    d.state_check("点面板一行打开分身", lambda s: not s["panel"] and d.status(s, "claude/工作") == "running", 25)
    pid = d.cli.entry("claude", "工作")["pid"]
    d.check("从面板打开后客户端进程存在", isinstance(pid, int) and process_path(pid) is not None, pid)
    d.send("status")
    d.state_check("面板已打开", lambda s: s["panel"])
    d.ax_check("退出 MultiRun", record=False)
    d.quit_ui("click", "退出 MultiRun")
    row = d.cli.entry("claude", "工作")
    d.check("从面板退出后客户端继续运行", not d.pids() and row["pid"] == pid, (d.pids(), row["pid"], pid))


def launch(d):
    d.cli("add", "claude", "公司")
    d.start(login=True)
    d.state_check("登录项启动不显示窗口", lambda s: not s["visible"])
    d.stop()
    identifier = d.cli.entry("claude", "公司")["id"]
    d.start(url="multirun://open?profile=" + identifier)
    d.state_check("链接启动不显示窗口但打开分身", lambda s: not s["visible"] and d.status(s, "claude/公司") == "running", 25)
    open_app(d.app, d.env, url="multirun://show")
    d.state_check("显示链接打开窗口", lambda s: s["visible"])
    d.stop()
    d.start("--args", "--update-restart")
    d.state_check("更新重启不显示窗口", lambda s: not s["visible"])
    d.stop()
    before = d.finder()
    d.start("-g", "--args", "--update-restart", "--show-window")
    d.state_check("更新后恢复窗口但不抢焦点", lambda s: s["visible"] and not s["active"] and front() == before)


def language(d):
    d.cli("add", "claude", "Work")
    d.cli("add", "codex", "Personal")
    (d.root / "user/Library/Application Support/Claude-Archive").mkdir(parents=True)
    kept = d.cli.open("claude/Work")
    d.start()
    d.key(",", True)
    d.state_check("打开中文设置", lambda s: s["title"] == "设置")
    d.send("picker", "语言", "English")
    d.alert()
    old = d.pids()
    try:
        d.alert("重新打开")
    except TimeoutError:
        if d.pids() == old:
            raise
    wait(lambda: d.pids() and d.pids() != old and not set(d.pids()) & set(old), "等待语言重启", 30)
    d.ready()
    menu = d.send("mainmenu")
    d.check("重启后菜单为英文", [title for title, _ in menu][1:] == ["File", "Edit", "View", "Window", "Help"], menu)
    d.check("运行中的分身没有退出", d.cli.entry("claude", "Work")["pid"] == kept, d.cli.entry("claude", "Work")["pid"])

    def english(name, lines):
        bad = [line for line in lines if any("\u3400" <= c <= "\u9fff" for c in line.replace("简体中文", ""))]
        d.check(name + " 没有汉字", bool(lines) and not bad, bad or lines)

    english("菜单", [str(menu)])
    d.send("tall-window")
    for title in ("Claude", "Codex", "Settings", "About"):
        d.click(title)
        d.state_check("切到 " + title, lambda s: s["title"] == title)
        english(title, d.ax())
    d.click("Claude")
    d.state_check("回到 Claude 页", lambda s: s["title"] == "Claude")
    d.menu("Work", "Profile Settings…")
    d.sheet("profileSettings")
    english("分身设置", d.ax())
    d.key("esc")
    d.closed()
    d.key("n", True)
    d.sheet("newProfile")
    english("新建弹窗", d.ax())
    d.key("esc")
    d.closed()
    d.send("mainitem", "File", "Import from Other Tools…")
    d.sheet("imports")
    english("导入弹窗", d.ax())
    d.key("esc")
    d.closed()
    d.menu("Work", "Delete Profile…")
    alert = d.alert()
    english("删除确认框", d.ax() + alert["texts"] + alert["buttons"])
    d.key("esc")


PARTS = {fn.__name__: fn for fn in (window, create, menus, pages, panel, launch, language)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--part", choices=PARTS, nargs="+")
    args = parser.parse_args()
    install_signals()
    total = Checker()
    results = []
    for part in args.part or PARTS:
        checker = Checker()
        root = temporary_root()
        started = time.monotonic()
        print("开始窗口段：" + part, flush=True)
        try:
            desktop = Desktop(args.app, root, checker, part)
            PARTS[part](desktop)
        except KeyboardInterrupt:
            checker.check("验收被中断", False, part)
            raise
        except Exception as error:
            checker.error(error)
        finally:
            finish(root, checker)
            checker.summary(part)
            total.passed += checker.passed
            total.failed += checker.failed
            elapsed = time.monotonic() - started
            results.append((part, checker.passed, checker.failed, elapsed))
            print(f"{part} 用时 {elapsed:.1f} 秒", flush=True)
    print("窗口验收各段结果：", flush=True)
    for part, passed, failed, elapsed in results:
        print(f"  {part}：{passed} 项通过，{failed} 项失败，{elapsed:.1f} 秒", flush=True)
    return total.summary()


if __name__ == "__main__":
    raise SystemExit(main())
