#!/bin/bash
# 用独立编译的测试入口把默认库固定在临时目录，避免误触真实历史。
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --disable-sandbox --target ChannelMonitorCore
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -D CLI_TEST -parse-as-library -I .build/debug/Modules \
    .build/debug/ChannelMonitorCore.build/*.swift.o Sources/channelmon/main.swift -o "$work/cli"
(
cd "$work"
python3 - <<'PY'
from pathlib import Path
import os
import pty
import sqlite3
import subprocess

def run(code, *args):
    result = subprocess.run(["./cli", *args], input="yes\n", capture_output=True, text=True, timeout=10)
    if result.returncode != code:
        raise SystemExit(f"{args}: expected {code}, got {result.returncode}: {result.stderr}")
    return result.stdout

def seed(path):
    with sqlite3.connect(path) as db:
        db.execute("CREATE TABLE snapshots(id TEXT PRIMARY KEY, captured_at REAL, payload_json BLOB)")
        db.execute("INSERT INTO snapshots VALUES('keep',1,X'00')")

def count(path):
    with sqlite3.connect(path) as db:
        return db.execute("SELECT COUNT(*) FROM snapshots").fetchone()[0]

seed("default.sqlite")
Path("alias").symlink_to("default.sqlite")
os.link("default.sqlite", "hardlink")
for command in [[], ["wipe"], ["watch"], ["snapshot"], ["evaluate"]]:
    for flag in ["--help", "-h"]:
        assert "channelmon wipe" in run(0, *command, flag)
for args in [
    [], ["bad"], ["snapshot", "--db", "other"], ["snapshot", "--pretty=yes"],
    ["evaluate", "--db"], ["watch", "--interval", "nan"], ["watch", "--interval=0"],
    ["watch", "--interval", "inf"], ["watch", "--db", "--interval", "1"],
    ["wipe"], ["wipe", "--db"], ["wipe", "--db="], ["wipe", "--db", "--yes"],
    ["wipe", "--yes", "--unknown"], ["wipe", "--yes", "--db", "a", "--db=b"],
    ["wipe", "--db=default.sqlite"], ["wipe", "--db", "alias"], ["wipe", "--db=hardlink"]
]:
    run(64, *args)
assert count("default.sqlite") == 1
for args in [["--db=custom one.sqlite"], ["--db", "custom two.sqlite"]]:
    name = args[-1].split("=")[-1]
    seed(name)
    run(0, "wipe", *args)
    assert count(name) == 0 and count("default.sqlite") == 1
# 模拟真实终端，分别验证取消和确认。
for answer, code, remaining in [(b"no\n", 1, 1), (b"yes\n", 0, 0)]:
    master, slave = pty.openpty()
    try:
        os.write(master, answer)
        result = subprocess.run(["./cli", "wipe"], stdin=slave, capture_output=True, timeout=10)
        assert result.returncode == code and count("default.sqlite") == remaining
    finally:
        os.close(master)
        os.close(slave)
with sqlite3.connect("default.sqlite") as db:
    db.execute("INSERT INTO snapshots VALUES('new',2,X'00')")
run(0, "wipe", "--yes")
assert count("default.sqlite") == 0
print("✅ CLI 参数、帮助、默认库保护及独立库清理测试通过")
PY
)
