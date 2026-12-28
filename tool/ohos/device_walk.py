#!/usr/bin/env python3
"""Walk SuperXD on one foreground HarmonyOS device. See docs/ohos.md."""

import argparse
from contextlib import contextmanager, nullcontext
from dataclasses import dataclass
import http.client
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import time

from frame_metrics import measure, surface_times

ROOT = Path(__file__).resolve().parents[2]
BUNDLE = "com.superxd.superxd"


class StopWalk(Exception):
    """Stop before the next input. Never include device text in the report."""


def catalog():
    proc = subprocess.run(
        ["flutter", "test", "--no-pub", "-r", "expanded",
         "--dart-define=SUPERXD_WALK_CATALOG=true", "test/ohos_walk_catalog_test.dart"],
        cwd=ROOT, env={**os.environ, "PUB_HOSTED_URL": "https://pub.dev"},
        capture_output=True, text=True, timeout=180,
    )
    match = re.search(r"SUPERXD_CATALOG=(\{.*\})", proc.stdout)
    if proc.returncode or not match:
        raise StopWalk("run test/ohos_walk_catalog_test.dart with the official Flutter SDK")
    return json.loads(match[1])


def hdc(*args):
    proc = subprocess.run(["hdc", *map(str, args)], capture_output=True, text=True, timeout=25)
    if proc.returncode or "[Fail]" in proc.stdout or "error:" in proc.stderr.lower():
        raise StopWalk("hdc request failed")
    return proc.stdout.strip()


def shell(*args):
    return hdc("shell", *args)


def current_pid():
    match = re.search(r"process name \[com\.superxd\.superxd\]\s+pid #(\d+)\s+uid #\d+\s+state #FOREGROUND",
                      shell("aa", "dump", "-r"))
    if not match:
        raise StopWalk("SuperXD must be in the foreground")
    return match[1]


def guard(pid):
    windows = shell("hidumper", "-s", "WindowManagerService", "-a", "-a")
    focus = re.search(r"^Focus window:\s*(\d+)", windows, re.M)
    if not focus or not re.search(rf"^superxd\d*\s+\d+\s+{pid}\s+{focus[1]}\s", windows, re.M):
        raise StopWalk("foreground changed or window obscured")


@contextmanager
def profile(pid):
    log = shell("hilog", "-x", "-P", pid)
    endpoints = re.findall(r"com\.superxd\.superxd/.*listening on http://127\.0\.0\.1:(\d+)/([\w=-]+)/", log)
    if not endpoints:
        raise StopWalk("relaunch Profile HAP to restore the VM service log")
    port, token = endpoints[-1]
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        local = sock.getsockname()[1]
    forward = (f"tcp:{local}", f"tcp:{port}")
    if "OK" not in hdc("fport", *forward):
        raise StopWalk("could not connect to the VM service")

    def vm(method):
        connection = http.client.HTTPConnection("127.0.0.1", local, timeout=8)
        try:
            connection.request("GET", f"/{token}/{method}")
            response = connection.getresponse()
            if response.status != 200:
                raise StopWalk("VM service rejected request")
            return json.loads(response.read(32 * 1024 * 1024))["result"]
        finally:
            connection.close()

    try:
        if str(vm("getVM")["pid"]) != pid:
            raise StopWalk("VM process changed")
        previous = vm("getVMTimelineFlags")["recordedStreams"]
        required = {"Dart", "Embedder", "GC"}
        changed = not required.issubset(previous)
        if changed:
            streams = ",".join(sorted(required.union(previous)))
            vm(f"setVMTimelineFlags?recordedStreams=[{streams}]")
        try:
            yield vm
        finally:
            if changed:
                vm("setVMTimelineFlags?recordedStreams=[" + ",".join(previous) + "]")
    finally:
        hdc("fport", "rm", *forward)


@dataclass(frozen=True, repr=False)
class Node:
    text: str
    clickable: bool
    selected: bool
    bounds: tuple

    @property
    def center(self):
        left, top, right, bottom = self.bounds
        return (left + right) // 2, (top + bottom) // 2


def nodes(tree):
    attrs = tree["attributes"]
    bounds = tuple(map(int, re.findall(r"-?\d+", attrs.get("bounds", ""))))
    if len(bounds) == 4 and attrs.get("text") and attrs.get("visible") != "false":
        yield Node(attrs["text"], attrs.get("clickable") == "true" and attrs.get("enabled") != "false",
                   attrs.get("selected") == "true", bounds)
    for child in tree.get("children", []):
        yield from nodes(child)


def layout(pid):
    guard(pid)
    with tempfile.TemporaryDirectory() as directory:
        dest = Path(directory) / "layout.json"
        remote = "/data/local/tmp/" + Path(directory).name + ".json"
        try:
            shell("uitest", "dumpLayout", "-b", BUNDLE, "-p", remote)
            hdc("file", "recv", remote, dest)
            tree = json.loads(dest.read_bytes())
        finally:
            shell("rm", "-f", remote)
    if not any(c["attributes"].get("bundleName") == BUNDLE for c in tree["children"]):
        raise StopWalk("layout does not belong to SuperXD")
    return list(nodes(tree))


def record(vm, pid, action):
    guard(pid)
    origin = vm("getVMTimelineMicros")["timestamp"] if vm else None
    if "No Error" not in shell("uitest", "uiInput", *action):
        raise StopWalk("input failed")
    time.sleep(.85)
    if vm is None:
        return {}
    end = vm("getVMTimelineMicros")["timestamp"]
    raw = shell("hidumper", "-s", "RenderService", "-a", "fps oh_flutter_1Surface")
    timeline = vm(f"getVMTimeline?timeOriginMicros={origin}&timeExtentMicros={end-origin}")
    return measure(timeline["traceEvents"], surface_times(raw), origin, end)


def has_title(screen, *titles):
    return any(not node.clickable and node.text in titles for node in screen)


def selected_tab(screen, name):
    return any(node.clickable and node.selected and node.text == name for node in screen)


def button(screen, name, first_line=False):
    matches = [n for n in screen if n.clickable and
               (n.text == name or (first_line and n.text.split("\n")[0] == name))]
    if len(matches) != 1:
        raise StopWalk("expected exactly one button: " + name)
    return matches[0].center


def content_status(step, screen):
    labels = {node.text.split("\n")[0] for node in screen}
    if labels.intersection({"重试", "重新加载"}):
        return "retry_visible"
    checks = {
        "account": {"退出应用账号", "让新设备登录", "修改密码"},
        "/toolbox/express": {"身份码", "去微信取件"},
        "/toolbox/chaoxing": {"扫签到二维码", "群聊签到"},
        "/toolbox/life/zhuli": {"优惠券", "订单", "充值"},
        "/toolbox/life/pangguai": {"附近门店"},
        "/toolbox/cinema": {"搜索", "看过的"},
        "/toolbox/short_video": {"解析", "下载管理"},
    }
    if step not in checks:
        return "title"
    if labels.intersection(checks[step]):
        return "controls"
    if labels.intersection({"登录", "同意并登录", "登录学习通账号", "获取验证码"}):
        return "login"
    return "unverified"


def locate_game(screen, titles, title):
    width = max(node.bounds[2] for node in screen)
    height = max(node.bounds[3] for node in screen)
    # Flutter clips item bounds to the viewport. Ignore partial rows and recent chips.
    visible = [(titles.index(n.text.split("\n")[0]), n) for n in screen if n.clickable
               and n.text.split("\n")[0] in titles and n.bounds[2] - n.bounds[0] > width * .4
               and n.bounds[3] - n.bounds[1] > height * .065]
    if not visible:
        raise StopWalk("no game cards visible")
    target = titles.index(title)
    rows = [n for i, n in visible if i == target and height * .19 < n.center[1] < height * .92]
    if len(rows) == 1:
        return ("click", *rows[0].center)
    if len(rows) > 1:
        raise StopWalk("ambiguous game card")
    direction = -1 if target < sum(i for i, _ in visible) / len(visible) else 1
    start, finish = (.67, .46) if direction == 1 else (.46, .67)
    return ("swipe", width // 2, int(height * start), width // 2, int(height * finish), int(height * .42))


class Walk:
    def __init__(self, entries, pid, vm, report):
        self.entries, self.pid, self.vm, self.report = entries, pid, vm, report
        self.screen = layout(pid)

    def save(self, **row):
        self.report.write(json.dumps(row, ensure_ascii=False) + "\n")
        self.report.flush()
        m = row.get("metrics", {})
        values = [str((m.get(k) or {}).get("max_ms", "-")) for k in ("ui", "raster", "animation")]
        print(row["status"], row["step"], *values, flush=True)

    def visit(self, step, action, expected):
        metrics = record(self.vm, self.pid, action)
        for attempt in range(3):
            self.screen = layout(self.pid)
            valid = expected(self.screen)
            content = content_status(step, self.screen)
            if valid and content != "unverified":
                break
            if attempt < 2:
                time.sleep(.4)
        self.save(step=step, status="visited" if valid else "unexpected", content=content, checks=attempt + 1, metrics=metrics)
        if not valid:
            raise StopWalk("unexpected destination: " + step)

    def enter(self, step, label, expected=None):
        point = button(self.screen, label, first_line=True)
        self.visit(step, ("click", *point), expected or (lambda screen: has_title(screen, label)))

    def back(self, step, expected):
        self.visit("back:" + step, ("keyEvent", "Back"), expected)

    def tab(self, route):
        title = self.entries["tabs"][route]
        if selected_tab(self.screen, title):
            return
        # HdsTabs' visible label can be offset from the Flutter accessibility hitbox.
        point = button(self.screen, title)
        labels = [n for n in self.screen if n.text == title and not n.clickable and n.center[1] >= point[1]]
        if len(labels) == 1:
            point = labels[0].center
        self.visit(route, ("click", *point), lambda screen: selected_tab(screen, title))

    def games(self):
        self._play(self.entries["games"])

    def cipher(self):
        self._play(("/playground/cipher",))

    def _play(self, routes):
        games = self.entries["games"]
        if any(route not in games for route in routes):
            raise StopWalk("game missing from catalog")
        self.tab("/service")
        self.enter("/playground", "游乐场")
        for route in routes:
            self.game(route, games[route])
        self.back("/playground", lambda screen: selected_tab(screen, "服务"))

    def game(self, route, title):
        seen = set()
        for attempt in range(18):
            if not has_title(self.screen, "游乐场"):
                raise StopWalk("not in playground")
            action = locate_game(self.screen, list(self.entries["games"].values()), title)
            if action[0] == "click":
                self.visit(route, action,
                           lambda screen: has_title(screen, title) and
                           any(n.clickable and n.text == "玩法" for n in screen))
                self.back(route, lambda screen: has_title(screen, "游乐场"))
                return
            position = tuple(n.bounds for n in self.screen if n.clickable)
            if position in seen or attempt == 17:
                break
            seen.add(position)
            guard(self.pid)
            shell("uitest", "uiInput", *action)
            time.sleep(.55)
            self.screen = layout(self.pid)
        self.save(step=route, status="not_visible")
        raise StopWalk("game missing or locked: " + route)

    def tabs(self):
        for route in ("/message", "/mine", "/today", "/service"):
            self.tab(route)

    # 仅按学校能力条件显隐的学业入口允许缺席；其余必选入口（课表、成绩等）必须唯一可见，缺席或重复均抛出 StopWalk。
    # 注：有评教能力时进入 /evaluation 会只读联网加载轮次与课程，走查随即返回、不触发任何写入操作。
    OPTIONAL_ACADEMIC_ROUTES = frozenset({"/evaluation"})

    def academic(self):
        self.tab("/service")
        self.enter("/academic", "学业")
        for path, title in self.entries["academic"].items():
            if path in self.OPTIONAL_ACADEMIC_ROUTES:
                matches = [
                    node for node in self.screen
                    if node.clickable and (node.text == title or node.text.split("\n")[0] == title)
                ]
                if not matches:
                    self.save(step=path, status="not_visible")
                    continue
            self.enter(path, title)
            if path == "/schedule":
                self.enter("manage", "管理课程")
                self.back("manage", lambda screen: has_title(screen, "课表"))
            self.back(path, lambda screen: has_title(screen, "学业"))
        self.enter("/academic/records", "同步记录")
        self.back("/academic/records", lambda screen: has_title(screen, "学业"))
        self.back("/academic", lambda screen: selected_tab(screen, "服务"))

    def settings(self):
        self.tab("/mine")
        if any(n.clickable and n.text.split("\n")[0] == "应用账号" for n in self.screen):
            self.enter("account", "应用账号")
            self.back("account", lambda screen: selected_tab(screen, "我的"))
        self.enter("appearance", "界面", lambda screen: has_title(screen, "外观模式"))
        self.back("appearance", lambda screen: selected_tab(screen, "我的"))
        self._about(include_all=True)

    def terms(self):
        self.tab("/mine")
        self._about(include_all=False)

    def _about(self, include_all):
        self.enter("about", "关于")
        pages = [("/legal/service", "用户协议")]
        if include_all:
            pages.extend([("/legal/privacy", "隐私政策"), ("licenses", "开源许可")])
        for path, title in pages:
            self.enter(path, title)
            self.back(path, lambda screen: has_title(screen, "关于"))
        self.back("about", lambda screen: selected_tab(screen, "我的"))

    def tools(self):
        self.tab("/service")
        self.enter("/toolbox", "百宝箱")
        self._tools("/toolbox", "百宝箱")
        self.back("/toolbox", lambda screen: selected_tab(screen, "服务"))

    def _tools(self, parent, parent_title):
        for path, title in self.entries["tools"].items():
            if path.rsplit("/", 1)[0] != parent:
                continue
            if not any(node.text == title and node.clickable for node in self.screen):
                self.save(step=path, status="not_visible")
                continue
            self.enter(path, title)
            self._tools(path, title)
            self.back(path, lambda screen: has_title(screen, parent_title))


def main():
    groups = ("tabs", "academic", "settings", "games", "tools", "terms", "cipher")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("groups", choices=groups, nargs="+")
    parser.add_argument("--output", required=True, type=Path, help="new local JSONL file")
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--smoke", action="store_true", help="check navigation without VM access or frame metrics")
    args = parser.parse_args()
    if not 1 <= args.rounds <= 10:
        parser.error("expected 1 to 10 rounds")
    targets = hdc("list", "targets").splitlines()
    if len(targets) != 1 or targets[0].startswith("["):
        raise StopWalk("connect exactly one device")
    entries = catalog()
    pid = current_pid()
    guard(pid)
    with (nullcontext() if args.smoke else profile(pid)) as vm, args.output.open("x", encoding="utf-8") as report:
        walk = Walk(entries, pid, vm, report)
        walk.save(step="catalog", status="inventory", entries=entries, mode="smoke" if args.smoke else "profile")
        if not any(selected_tab(walk.screen, name) for name in entries["tabs"].values()):
            raise StopWalk("start at the signed-in home screen")
        for _ in range(args.rounds):
            for group in args.groups:
                getattr(walk, group)()
        walk.tab("/today")


if __name__ == "__main__":
    try:
        main()
    except StopWalk as error:
        raise SystemExit(str(error)) from None
