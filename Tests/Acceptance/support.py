"""验收共用的隔离、进程检查和清理。"""
import ctypes
import struct
import hashlib
import json
import os
import platform
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import tempfile
import time
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[2]
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
PREFIXES = ("MULTIRUN_", "CLAUDE_", "CODEX_", "ANTHROPIC_", "OPENAI_")
MARKER = "MULTIRUN-PROBE-ENABLED"
LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")
LIBPROC.proc_pidpath.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
LIBPROC.proc_pidpath.restype = ctypes.c_int


class Checker:
    def __init__(self):
        self.passed = 0
        self.failed = 0

    def check(self, name, condition, actual):
        if condition:
            self.passed += 1
            print("通过：" + name, flush=True)
        else:
            self.failed += 1
            print(f"失败：{name}，实际值：{actual!r}", flush=True)
        return bool(condition)

    def require(self, name, condition, actual):
        if not self.check(name, condition, actual):
            raise AssertionError(name)

    def error(self, error):
        if not isinstance(error, AssertionError):
            self.check("执行异常", False, str(error) or type(error).__name__)

    def summary(self, part=""):
        if self.passed + self.failed == 0:
            self.check("至少执行一项", False, 0)
        print(f"汇总{(' ' + part) if part else ''}：{self.passed} 项通过，{self.failed} 项失败", flush=True)
        return int(bool(self.failed))


def wait(predicate, description="等待条件", timeout=20, actual=None):
    deadline = time.monotonic() + timeout
    while True:
        value = predicate()
        if value:
            return value
        if time.monotonic() >= deadline:
            raise TimeoutError(f"{description}，实际值：{actual() if actual else value!r}")
        time.sleep(0.15)


class CommandError(RuntimeError):
    def __init__(self, command, result):
        self.command = Path(str(command)).name
        self.code = result.returncode
        super().__init__(f"{self.command} 退出码 {self.code}：{result.stderr.strip()}")


def run(*args, env=None, success=True, timeout=120):
    result = subprocess.run([str(arg) for arg in args], env=env, capture_output=True,
                            text=True, timeout=timeout)
    if success and result.returncode:
        raise CommandError(args[0], result)
    return result


def clean_env(root, isolated_home=True):
    env = {k: v for k, v in os.environ.items() if not k.startswith(PREFIXES)}
    env["MULTIRUN_HOME"] = str(root)
    if isolated_home:
        (root / "user").mkdir(exist_ok=True)
        env["HOME"] = str(root / "user")
    return env


def open_app(app, env, *arguments, new=False, url=None):
    # LaunchServices 同样需要显式收到隔离环境，不能依赖调用 open 的进程环境。
    command = ["/usr/bin/open"]
    if new:
        command.append("-n")
    if url:
        command.extend(("-a", app, url))
    else:
        command.append(app)
    for key, value in env.items():
        if key.startswith("MULTIRUN_") or key == "HOME":
            command.extend(("--env", key + "=" + value))
    return run(*command, *arguments, env=env)


def temporary_root():
    root = Path(tempfile.mkdtemp(prefix="mr", dir="/private/tmp"))
    registry = os.environ.get("MR_ACCEPT_ROOTS")
    if registry:
        with open(registry, "a") as log:
            log.write(str(root) + "\n")
    return root


def install_signals():
    def interrupted(number, frame):
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)


def within(path, root):
    return Path(path).is_relative_to(root)


def process_path(pid):
    buffer = ctypes.create_string_buffer(4096)
    if LIBPROC.proc_pidpath(pid, buffer, len(buffer)) <= 0:
        return None
    return Path(os.fsdecode(buffer.value)).resolve()


def processes():
    result = []
    for line in run("/bin/ps", "-axo", "pid=,ppid=,command=").stdout.splitlines():
        fields = line.strip().split(None, 2)
        if len(fields) == 3:
            result.append((int(fields[0]), int(fields[1]), fields[2]))
    return result


def pids_at(executable):
    return sorted(pid for pid, _, _ in processes() if process_path(pid) == executable.resolve())


def process_arguments(pid, read_environment=False):
    # Darwin 的 KERN_PROCARGS2 依次包含 argc、可执行文件、argv 和环境。
    libc = ctypes.CDLL(None)
    libc.sysctl.argtypes = (ctypes.POINTER(ctypes.c_int), ctypes.c_uint, ctypes.c_void_p,
                            ctypes.POINTER(ctypes.c_size_t), ctypes.c_void_p, ctypes.c_size_t)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    limit = ctypes.c_int()
    limit_size = ctypes.c_size_t(ctypes.sizeof(limit))
    if libc.sysctl((ctypes.c_int * 2)(1, 8), 2, ctypes.byref(limit), ctypes.byref(limit_size), None, 0) != 0 or limit.value < 4:
        return [], {}
    size = ctypes.c_size_t(limit.value)
    buffer = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buffer, ctypes.byref(size), None, 0) != 0:
        return [], {}
    data = buffer.raw[:size.value]
    argc = struct.unpack_from("=i", data)[0]
    end = data.find(b"\0", 4)
    if argc <= 0 or argc > 100000 or end < 0:
        return [], {}
    fields = data[end + 1:].lstrip(b"\0").split(b"\0")
    argv = [os.fsdecode(item) for item in fields[:argc]]
    environment = {}
    if not read_environment:
        return argv, environment
    for item in fields[argc:]:
        if not item:
            break
        key, separator, value = item.partition(b"=")
        if separator:
            environment[os.fsdecode(key)] = os.fsdecode(value)
    return argv, environment


def data_directory(argv):
    values = []
    for index, arg in enumerate(argv):
        if arg.startswith("--user-data-dir="):
            values.append(arg.split("=", 1)[1])
        elif arg == "--user-data-dir" and index + 1 < len(argv):
            values.append(argv[index + 1])
    return Path(values[0]).resolve() if len(values) == 1 and values[0].startswith("/") else None


def owned_processes(root):
    result = {}
    for pid, _, command in processes():
        path = process_path(pid)
        if path and within(path, root):
            result[pid] = str(path)
        elif "--user-data-dir" in command:
            # ps 的文字只用于缩小候选范围，确认真实 argv 后才能清理。
            argv, _ = process_arguments(pid)
            directory = data_directory(argv)
            if directory and within(directory, root):
                result[pid] = str(path or "")
    return result


def stop_owned(root):
    for sig, timeout in ((signal.SIGTERM, 8), (signal.SIGKILL, 5)):
        for pid in owned_processes(root):
            if pid in owned_processes(root):
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
        try:
            wait(lambda: not owned_processes(root), "等待临时进程退出", timeout)
            return {}
        except TimeoutError:
            pass
    return owned_processes(root)


def unregister(root):
    for app in sorted(root.rglob("*.app")):
        if not app.is_symlink() and within(app.resolve(), root):
            run(LSREGISTER, "-u", app, success=False)


def finish(root, checker):
    if not checker.passed and not checker.failed:
        checker.check("至少执行一项", False, 0)
    try:
        left = stop_owned(root)
        checker.check("没有残留进程", not left, left)
        unregister(root)
    except Exception as error:
        checker.error(error)
    if checker.failed or not checker.passed:
        print("目录保留：" + str(root), flush=True)
    else:
        shutil.rmtree(root)


def compiled_tool(name, source, *flags):
    cache = PROJECT / ".build/accept-tools"
    cache.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256(source.read_bytes() + repr(flags).encode()).hexdigest()[:16]
    binary = cache / (name + "-" + digest)
    if not binary.exists():
        with tempfile.TemporaryDirectory(dir=cache) as staging:
            temporary = Path(staging) / name
            run("xcrun", "swiftc", "-swift-version", "5", "-target", platform.machine() + "-apple-macosx14.0",
                "-module-cache-path", PROJECT / ".build/clang", *flags, source, "-o", temporary)
            temporary.replace(binary)
    return binary


def tool(*args, env=None):
    binary = compiled_tool("Tool", PROJECT / "Tests/Acceptance/Tool.swift")
    return run(binary, *args, env=env).stdout.strip()


def front():
    fields = tool("front").split()
    return int(fields[0]) if fields else 0


def windows(pids):
    if not pids:
        return []
    return [tuple(map(int, line.split())) for line in tool("windows", *pids).splitlines()]


def fake_clients(root, app, env):
    binary = compiled_tool("FakeClient", PROJECT / "Tests/FakeClient/Client.swift", "-parse-as-library", "-O")
    for client in ("claude", "codex"):
        bundle = root / ("Fake-" + client + ".app")
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        shutil.copy2(binary, contents / "MacOS/FakeClient")
        shutil.copy2(app / "Contents/Resources/AppIcon.icns", contents / "Resources/AppIcon.icns")
        info = {"CFBundleName": "MultiRun 测试 " + client, "CFBundleIdentifier": "dev.multirun.fake" + client,
                "CFBundleExecutable": "FakeClient", "CFBundlePackageType": "APPL", "CFBundleIconFile": "AppIcon",
                "CFBundleShortVersionString": "0.0", "CFBundleVersion": "1", "LSUIElement": True,
                "MultiRunLogDirectory": str(root / "logs")}
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "--sign", "-", bundle)
        env["MULTIRUN_" + client.upper() + "_APP"] = str(bundle)


class CLI:
    def __init__(self, app, env):
        self.path = app / "Contents/Helpers/multirun"
        self.env = env

    def __call__(self, *args, success=True):
        return run(self.path, *args, env=self.env, success=success, timeout=70)

    def entries(self):
        return json.loads(self("list", "--json").stdout)

    def entry(self, client, name):
        return next(row for row in self.entries() if row["client"] == client and row["name"] == name)

    def open(self, selector):
        return int(self("open", selector).stdout.strip())


def file_listing(directory):
    result = {}
    if directory.is_file():
        info = directory.stat()
        return {directory.name: (info.st_size, info.st_mtime_ns)}
    if directory.exists():
        for path in directory.rglob("*"):
            try:
                if path.is_file():
                    info = path.stat()
                    result[str(path.relative_to(directory))] = (info.st_size, info.st_mtime_ns)
            except FileNotFoundError:
                continue
    return result


def differences(before, after):
    return sorted(str(key) for key in before.keys() | after.keys() if before.get(key) != after.get(key))


def process_tree(pid):
    rows = processes()
    tree = [pid]
    for parent in tree:
        tree.extend(child for child, ppid, _ in rows if ppid == parent and child not in tree)
    return tree


def open_files(pid):
    pids = ",".join(map(str, process_tree(pid)))
    result = run("/usr/sbin/lsof", "-nP", "-Fn", "-p", pids, success=False)
    return {Path(line[1:]).resolve() for line in result.stdout.splitlines() if line.startswith("n/")}


class BackupConflict(RuntimeError):
    pass


class UserState:
    """真实客户端可能登记浏览器连接文件，只有本轮写入的路径才能还原。"""
    def __init__(self, root, backup, checker):
        import fcntl
        self.root = root
        self.backup = backup
        self.checker = checker
        self.home = Path.home()
        self.support = self.home / "Library/Application Support"
        self.backup.parent.mkdir(parents=True, exist_ok=True)
        self.lock = (self.backup.parent / "native-hosts.lock").open("a")
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.recover()
            self.initial_hosts = self.manifests()
            self.handler = tool("handler", "claude")
            self.agents = self.launch_agents()
            self.dock = self.dock_state()
            self.profiles = self.profile_hash()
            self.pids = self.user_pids()
            self.default_data = {}
            for directory, client in self.default_directories().items():
                if self.client_running(client):
                    print(f"没有核对：正在运行（{directory.name}）", flush=True)
                    self.default_data[directory] = None
                else:
                    self.default_data[directory] = file_listing(directory)
            self.save_backup()
        except BaseException:
            self.lock.close()
            raise

    def manifests(self):
        paths = set(self.support.glob("*/NativeMessagingHosts/*.json"))
        paths.update(self.support.glob("*/*/NativeMessagingHosts/*.json"))
        result = {}
        for path in sorted(paths):
            if path.is_file():
                info = path.stat()
                result[path] = (path.read_bytes(), info.st_mtime_ns, info.st_atime_ns, stat.S_IMODE(info.st_mode))
        return result

    @staticmethod
    def points_to(data, root):
        try:
            path = json.loads(data).get("path")
            return isinstance(path, str) and within(Path(path).resolve(), root.resolve())
        except (ValueError, AttributeError, TypeError):
            return False

    def save_backup(self):
        staging = Path(tempfile.mkdtemp(prefix=".native-hosts-", dir=self.backup.parent))
        try:
            records = []
            for index, (path, (data, mtime, atime, mode)) in enumerate(self.initial_hosts.items()):
                filename = f"{index}.json"
                target = staging / filename
                target.write_bytes(data)
                os.utime(target, ns=(atime, mtime))
                records.append({"path": str(path), "file": filename, "mtime": mtime, "atime": atime, "mode": mode})
            (staging / "manifest.json").write_text(json.dumps({"root": str(self.root), "files": records}, indent=2))
            staging.rename(self.backup)
        finally:
            if staging.exists():
                shutil.rmtree(staging)

    def restore(self, root, original, allowed):
        current = self.manifests()
        conflicts = []
        for path in sorted(current.keys() | original.keys()):
            before = original.get(path)
            now = current.get(path)
            if before and now and before[:2] == now[:2]:
                continue
            if not now or not allowed or not self.points_to(now[0], root):
                conflicts.append(str(path))
                continue
            staged = None
            try:
                if before:
                    data, mtime, atime, mode = before
                    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".mr-restore-", delete=False) as stream:
                        staged = Path(stream.name)
                        stream.write(data)
                    os.chmod(staged, mode)
                    os.utime(staged, ns=(atime, mtime))
                # 写完备份后再次核对当前文件，避免覆盖刚刚被其他应用改过的内容。
                if not path.exists() or path.read_bytes() != now[0] or path.stat().st_mtime_ns != now[1]:
                    conflicts.append(str(path))
                    continue
                if staged:
                    staged.replace(path)
                else:
                    path.unlink()
            except OSError:
                conflicts.append(str(path))
            finally:
                if staged:
                    staged.unlink(missing_ok=True)
        current = self.manifests()
        changed = differences({p: v[:2] for p, v in original.items()}, {p: v[:2] for p, v in current.items()})
        return sorted(set(conflicts) | set(changed))

    def recover(self):
        if not self.backup.exists():
            return
        manifest = json.loads((self.backup / "manifest.json").read_text())
        root = Path(manifest["root"])
        if root.parent != Path("/private/tmp") or not root.name.startswith("mr"):
            raise RuntimeError("上次的备份临时目录无效")
        original = {}
        for row in manifest["files"]:
            path = Path(row["path"])
            if not within(path, self.support) or path.parent.name != "NativeMessagingHosts":
                raise RuntimeError("上次的备份清单路径无效")
            original[path] = ((self.backup / row["file"]).read_bytes(), row["mtime"], row["atime"], row["mode"])
        conflicts = self.restore(root, original, allowed=not root.exists() and not owned_processes(root))
        if conflicts:
            raise BackupConflict(f"上次的浏览器连接文件备份仍需处理：{conflicts}")
        shutil.rmtree(self.backup)
        print("已核对并恢复上次留下的浏览器连接文件", flush=True)

    def launch_agents(self):
        directory = self.home / "Library/LaunchAgents"
        return sorted(p.name for p in directory.iterdir()) if directory.exists() else []

    @staticmethod
    def dock_state():
        result = run("defaults", "read", "com.apple.dock", "persistent-apps", success=False)
        return hashlib.sha256(result.stdout.encode()).hexdigest(), result.returncode

    def profile_hash(self):
        path = self.support / "MultiRun/profiles.json"
        return hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else None

    def user_pids(self):
        names = {"Claude", "ChatGPT", "Codex", "MultiRun", "MultiRunApp"}
        result = {}
        for pid, _, command in processes():
            path = process_path(pid)
            if path and path.name in names and (path.parent.name == "MacOS" or path.name == "MultiRunApp") and not within(path, self.root) and "--type=" not in command:
                result[pid] = str(path)
        return result

    def client_running(self, client):
        names = {"Claude", "claude"} if client == "claude" else {"ChatGPT", "Codex", "codex"}
        for pid, _, command in processes():
            path = process_path(pid)
            if path and not within(path, self.root):
                if path.name in names or any(re.search(r"/" + name + r"(?: |$)", command) for name in names):
                    return True
        return False

    def default_directories(self):
        return {self.support / "Claude": "claude", self.support / "Claude-3p": "claude",
                self.home / ".claude": "claude", self.home / ".claude.json": "claude",
                self.support / "Codex": "codex", self.support / "ChatGPT": "codex", self.home / ".codex": "codex"}

    def verify_files(self, pid, entry, others):
        files = open_files(pid)
        mine = Path(entry["dataDirectory"]).resolve().parent
        forbidden = list(self.default_directories()) + [self.home / ".multi-run", self.support / "MultiRun"]
        forbidden += list(self.support.glob("Claude-*")) + list(self.home.glob(".claude-*")) + list(self.home.glob(".codex-*"))
        forbidden += [Path(row["dataDirectory"]).resolve().parent for row in others]
        leaks = sorted(str(path) for path in files if any(within(path, directory.resolve()) for directory in forbidden))
        own = sum(within(path, mine) for path in files)
        self.checker.require("只打开自己的分身目录中的数据", own > 0 and not leaks, {"自己的文件数": own, "越界路径": leaks})

    def verify(self, clients_stopped):
        check = self.checker.check
        try:
            if clients_stopped:
                conflicts = self.restore(self.root, self.initial_hosts, allowed=True)
                if check("浏览器连接文件的内容和修改时间一致", not conflicts, conflicts):
                    shutil.rmtree(self.backup)
                else:
                    print("备份保留：" + str(self.backup), flush=True)
            else:
                check("客户端全部退出后才能还原浏览器连接文件", False, owned_processes(self.root))
                print("备份保留：" + str(self.backup), flush=True)
            # 注销副本后，系统需要一点时间刷新链接处理者。
            try:
                wait(lambda: tool("handler", "claude") == self.handler, "等待链接处理者恢复", 15)
            except TimeoutError:
                pass
            handler = tool("handler", "claude")
            check("claude:// 链接处理者未变", handler == self.handler, (self.handler, handler))
            agents = self.launch_agents()
            check("登录项目录未变", agents == self.agents, (self.agents, agents))
            dock = self.dock_state()
            check("程序坞未变", dock == self.dock, {"相同": dock == self.dock})
            profiles = self.profile_hash()
            check("用户 MultiRun 列表未变", profiles == self.profiles, {"哈希相同": profiles == self.profiles})
            pids = self.user_pids()
            check("用户主进程未变", pids == self.pids, (self.pids, pids))
            for directory, client in self.default_directories().items():
                before = self.default_data[directory]
                if before is None or self.client_running(client):
                    print(f"没有核对：正在运行（{directory.name}）", flush=True)
                    continue
                after = file_listing(directory)
                changed = differences(before, after)
                check(f"默认数据目录未变（{directory.name}）", not changed, changed[:30])
        finally:
            self.lock.close()


class RealClient:
    def __init__(self, app, root, checker, client, official, state):
        self.root = root
        self.checker = checker
        self.check = checker.require
        self.client = client
        self.state = state
        self.env = clean_env(root, isolated_home=False)
        self.env.update(MULTIRUN_QUIET="1", MULTIRUN_LANGUAGE="zh-Hans",
                        ANTHROPIC_API_KEY="MR_ACCEPT_SENTINEL", OPENAI_API_KEY="MR_ACCEPT_SENTINEL",
                        ANTHROPIC_BASE_URL="http://127.0.0.1:9", OPENAI_BASE_URL="http://127.0.0.1:9",
                        CLAUDE_CONFIG_DIR="MR_ACCEPT_SENTINEL", CODEX_HOME="MR_ACCEPT_SENTINEL")
        self.cli = CLI(app, self.env)
        system = next(row for row in self.cli.entries() if row["client"] == client and row["origin"] == "system")
        self.check("客户端来源正确", system.get("applicationPath") == str(official), system.get("applicationPath"))

    def entry(self, name):
        return self.cli.entry(self.client, name)

    def add(self, name):
        self.cli("add", self.client, name)
        return self.entry(name)

    def open(self, name):
        return self.cli.open(self.client + "/" + name)

    def open_visible(self, name):
        """打开并等窗口出现。Codex 在启动途中失去焦点时可能不显示窗口，所以逐个打开。"""
        pid = self.open(name)
        wait(lambda: any(row[1] > 200 and row[2] > 200 for row in windows([pid])), f"等待 {name} 的真实客户端窗口", 45,
             actual=lambda: windows([pid]))
        return pid

    def alive(self, pid):
        path = process_path(pid)
        return path is not None and within(path, self.root)

    def check_pair(self, a, b, pa, pb):
        self.check("两个新分身同时运行", pa != pb and self.alive(pa) and self.alive(pb), (pa, pb))
        def shown():
            return {row[0] for row in windows([pa, pb]) if row[1] > 200 and row[2] > 200}
        wait(lambda: shown() == {pa, pb}, "等待两个真实客户端窗口", 45, actual=lambda: windows([pa, pb]))
        self.check("两个窗口均显示", shown() == {pa, pb}, windows([pa, pb]))
        same = self.open(a)
        self.check("重复打开得到同一进程", same == pa, (same, pa))
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline and self.alive(pa) and self.alive(pb):
            time.sleep(0.2)
        self.check("启动后没有崩溃", self.alive(pa) and self.alive(pb), (self.alive(pa), self.alive(pb)))
        self.verify_instance(a, pa, [self.entry(b)])
        self.verify_instance(b, pb, [self.entry(a)])

    def verify_instance(self, name, pid, others):
        entry = self.entry(name)
        self.state.verify_files(pid, entry, others)
        # 仅比较所需的值，失败时只报告变量名和布尔结果。
        argv, environment = process_arguments(pid, read_environment=True)
        home = entry["homeDirectory"]
        expected = {"CLAUDE_CONFIG_DIR": home} if self.client == "claude" else {
            "CODEX_HOME": home, "CODEX_SQLITE_HOME": home, "CODEX_ELECTRON_USER_DATA_PATH": entry["dataDirectory"]}
        matches = {key: environment.get(key) == value for key, value in expected.items()}
        unexpected = [key for key in environment if key.startswith(PREFIXES) and key not in expected]
        leaked = any("MR_ACCEPT_SENTINEL" in value for value in environment.values())
        directory_ok = data_directory(argv) == Path(entry["dataDirectory"]).resolve()
        self.check("环境变量和数据目录参数正确且探测值未泄漏",
                   all(matches.values()) and directory_ok and not unexpected and not leaked,
                   {"目录变量": matches, "参数正确": directory_ok, "额外变量": unexpected, "探测值泄漏": leaked})
        path = process_path(pid)
        bundle = next((parent for parent in path.parents if parent.suffix == ".app"), None) if path else None
        self.check("从带分身名称的临时副本运行", bundle is not None and within(bundle, self.root) and name in bundle.stem,
                   str(bundle))
        if self.client == "claude":
            assessment = run("/usr/sbin/spctl", "--assess", "--type", "execute", bundle, success=False)
            self.check("系统认可 Claude 副本签名", assessment.returncode == 0, assessment.returncode)

    def quit(self, name, pid):
        self.cli("quit", self.client + "/" + name)
        wait(lambda: not self.alive(pid), "等待真实客户端退出", 30)

    def cleanup(self):
        try:
            for entry in self.cli.entries():
                if entry["client"] == self.client and entry["origin"] != "system" and entry["pid"] in owned_processes(self.root):
                    self.cli("quit", entry["id"], success=False)
        finally:
            left = stop_owned(self.root)
            self.checker.check("没有残留进程", not left, left)
            unregister(self.root)
        return not left


def real_main(client, scenario):
    import argparse
    parser = argparse.ArgumentParser(description="真实客户端隔离验收")
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--backup", type=Path, required=True)
    args = parser.parse_args()
    official_names = ["Claude.app"] if client == "claude" else ["ChatGPT.app", "Codex.app"]
    identifier = "com.anthropic.claudefordesktop" if client == "claude" else "com.openai.codex"
    official = None
    for name in official_names:
        candidate = Path("/Applications") / name
        try:
            info = plistlib.loads((candidate / "Contents/Info.plist").read_bytes())
        except (OSError, ValueError, plistlib.InvalidFileException):
            continue
        if info.get("CFBundleIdentifier") == identifier:
            official = candidate
            break
    if official is None:
        print("没有运行：未安装 " + client, flush=True)
        return 75
    install_signals()
    root = temporary_root()
    checker = Checker()
    state = None
    harness = None
    try:
        state = UserState(root, args.backup, checker)
        harness = RealClient(args.app, root, checker, client, official, state)
        scenario(harness)
    except KeyboardInterrupt:
        checker.check("验收被中断", False, client)
    except Exception as error:
        # 真实客户端的命令错误可能含环境或文件内容，只报告异常类别。
        if not isinstance(error, AssertionError):
            if isinstance(error, CommandError):
                detail = f"{error.command} 退出码 {error.code}"
            elif isinstance(error, subprocess.TimeoutExpired):
                detail = f"命令超时（{error.timeout} 秒）"
            elif isinstance(error, (TimeoutError, BackupConflict)):
                detail = str(error)
            else:
                detail = type(error).__name__
            checker.check("执行异常", False, detail)
    finally:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        stopped = False
        try:
            if harness:
                stopped = harness.cleanup()
            else:
                stopped = not stop_owned(root)
                unregister(root)
        except Exception as error:
            checker.check("清理失败", False, type(error).__name__)
            stopped = not owned_processes(root)
        finally:
            if state:
                try:
                    state.verify(stopped)
                except Exception as error:
                    checker.check("用户状态核对异常", False, type(error).__name__)
        if checker.failed:
            print("目录保留：" + str(root), flush=True)
        else:
            shutil.rmtree(root)
    return checker.summary()


def watch_result(log, registry, workspace):
    roots = [Path(workspace)]
    if Path(registry).exists():
        roots.extend(Path(line) for line in Path(registry).read_text().splitlines())
    checker = Checker()
    rows = [json.loads(line) for line in Path(log).read_text().splitlines()]
    locks = [row["state"] for row in rows if row["type"] == "lock"]
    observations = [row for row in rows if row["type"] in ("front", "window")]
    hits = [row for row in observations if any(within(Path(path).resolve(), root.resolve()) for root in roots
                                       for path in (row["path"], row.get("testBundle")) if path)]
    for row in hits:
        stamp = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(row["time"]))
        kind = "前台" if row["type"] == "front" else "窗口"
        print(f"  {stamp} {kind} {row['path']}（pid {row['pid']}，{row['width']}×{row['height']}）")
    if not hits and "locked" in locks:
        print("没有运行：期间屏幕锁着，请解锁后重跑", flush=True)
        return 75
    checker.check("焦点记录包含启动时的前台应用或屏幕窗口", bool(observations), len(observations))
    checker.check("锁屏状态可核对", bool(locks) and "unknown" not in locks, locks)
    checker.check("后台验收期间没有测试窗口或前台应用", not hits, len(hits))
    return checker.summary()


if __name__ == "__main__":
    import sys
    if sys.argv[1] == "tool":
        print(compiled_tool("Tool", PROJECT / "Tests/Acceptance/Tool.swift"))
    elif sys.argv[1] == "fake-client":
        print(compiled_tool("FakeClient", PROJECT / "Tests/FakeClient/Client.swift", "-parse-as-library", "-O"))
    elif sys.argv[1] == "watch-result":
        sys.exit(watch_result(*sys.argv[2:]))
