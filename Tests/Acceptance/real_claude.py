#!/usr/bin/env python3
"""用两个全新分身验收真实 Claude 的启动和隔离，不登录。"""
from support import real_main


def scenario(harness):
    harness.add("A")
    harness.add("B")
    a = harness.open_visible("A")
    b = harness.open_visible("B")
    harness.check_pair("A", "B", a, b)
    harness.quit("A", a)
    harness.check("退出 A 不影响 B", not harness.alive(a) and harness.alive(b), (harness.alive(a), harness.alive(b)))
    harness.quit("B", b)
    harness.check("B 正常退出", not harness.alive(b), b)


if __name__ == "__main__":
    raise SystemExit(real_main("claude", scenario))
