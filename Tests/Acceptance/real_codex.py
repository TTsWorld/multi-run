#!/usr/bin/env python3
"""用全新分身验收真实 Codex 的启动、分组和复制设置，不登录。"""
import json
from pathlib import Path

from support import real_main, wait, windows


def scenario(harness):
    a = harness.add("A")
    b = harness.add("B")
    ha = Path(a["homeDirectory"])
    hb = Path(b["homeDirectory"])
    harness.cli("group", "create", "codex", "团队")
    catalog = json.loads((harness.root / "support/profiles.json").read_text())
    group = catalog["groups"][0]["id"]
    shared = harness.root / "profiles" / ("codex-g-" + group[:8].lower()) / "home"
    (shared / "AGENTS.md").write_text("团队指令\n")
    (shared / "skills/demo").mkdir(parents=True)
    (shared / "skills/demo/SKILL.md").write_text("---\nname: demo\ndescription: 演示\n---\n内容\n")
    (ha / "config.toml").write_text(f'model_reasoning_effort = "low"\n\n[projects."{ha}/work"]\ntrust_level = "trusted"\n')
    (hb / "config.toml").write_text('model_reasoning_effort = "high"\n')
    harness.cli("group", "set", "A", "团队")
    pa, pb = map(int, harness.cli("open", "codex/A", "codex/B").stdout.splitlines())
    harness.check_pair("A", "B", pa, pb)
    links = [ha / "AGENTS.md", ha / "skills/demo"]
    harness.check("分组的指令和技能链接正确", all(p.is_symlink() and p.resolve().is_relative_to(shared) for p in links),
                  [(p.name, p.is_symlink()) for p in links])
    harness.check("系统技能没有写进分组", not (shared / "skills/.system").exists(), (shared / "skills/.system").exists())
    config_a, config_b = ha / "config.toml", hb / "config.toml"
    independent = [config_a.is_file() and not config_a.is_symlink(), config_b.is_file() and not config_b.is_symlink(),
                   not (shared / "config.toml").exists(),
                   'model_reasoning_effort = "low"' in config_a.read_text(),
                   'model_reasoning_effort = "high"' in config_b.read_text()]
    harness.check("config.toml 各自独立且保留设置", all(independent), independent)
    harness.cli("duplicate", "A", "C")
    harness.check("运行中可以只复制设置", harness.alive(pa), pa)
    c = harness.entry("C")
    hc = Path(c["homeDirectory"])
    credentials = {"auth.json", "auth.json.lock", "credentials", "credentials.json", ".credentials.json",
                   "mcp-auth.json", "mcp-oauth", "sessions", "archived_sessions", "session_index.jsonl", "history.jsonl", "memories"}
    copied = list(hc.rglob("*")) + list(Path(c["dataDirectory"]).rglob("*"))
    excluded = [str(path.relative_to(hc.parent)) for path in copied
                if path.name.lower() in credentials or ".sqlite" in path.name.lower() or path.name.lower().endswith((".db", ".db-wal", ".db-shm"))]
    harness.check("复制不带登录、数据库和会话", not excluded, excluded)
    data = list(Path(c["dataDirectory"]).iterdir())
    harness.check("只复制设置时桌面数据目录为空", not data, [path.name for path in data])
    text = (hc / "config.toml").read_text()
    harness.check("复制后的路径指向自己", str(ha) not in text and str(hc / "work") in text,
                  {"旧路径存在": str(ha) in text, "新路径存在": str(hc / "work") in text})
    harness.check("复制分身沿用分组和链接", c.get("group") == group and (hc / "AGENTS.md").is_symlink() and (hc / "AGENTS.md").resolve() == shared / "AGENTS.md",
                  (c.get("group"), (hc / "AGENTS.md").is_symlink(), (hc / "AGENTS.md").resolve()))
    pc = harness.open("C")
    wait(lambda: windows([pc]), "等待复制分身窗口", 40)
    harness.verify_instance("C", pc, [harness.entry("A"), harness.entry("B")])
    harness.quit("A", pa)
    harness.check("退出 A 不影响 B 和 C", not harness.alive(pa) and harness.alive(pb) and harness.alive(pc),
                  (harness.alive(pa), harness.alive(pb), harness.alive(pc)))
    harness.quit("B", pb)
    harness.quit("C", pc)
    harness.check("其余分身正常退出", not harness.alive(pb) and not harness.alive(pc), (harness.alive(pb), harness.alive(pc)))


if __name__ == "__main__":
    raise SystemExit(real_main("codex", scenario))
