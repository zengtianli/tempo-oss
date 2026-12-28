"""离屏跑 Tempo 主程序时不让系统多登记一份扩展（方案第 1 条，owner-standard-20261127.md）。

主程序的离屏自检会起 NSApplication，向 LaunchServices 报到；不拦的话，被跑的那份包（build/Tempo.app，或验收拷出来的副本）
连同里面的扩展会被登记成第二份 cyou.tianli.tempo.extension，压在装机那份前面，build.sh 见到它就拒绝构建，
Safari 也可能因此删扩展存储（2026-10-06、11-19、11-24 都出过）。

做法和 Tests/clean_env.py 一样（它也从这里引用）：
  · 跑主程序时套沙箱，只挡 com.apple.lsd.modifydb（sandboxed()）；
  · 跑前跑后核 pluginkit，多出来的扩展当场注销连同它所在的包，并判失败（Guard.added）；
  · 被跑的包自己那条 LaunchServices 登记挡不住，跑之前没有、跑完多出来的注销并回读；跑之前就有的不动。
"""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path.home() / "Dev/tools/dev/lib/tools/macapp"))
from clean_env import ls_registered_under  # noqa: E402  共享原版

EXTENSION = "cyou.tianli.tempo.extension"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
NO_REGISTRATION = '(deny mach-lookup (global-name "com.apple.lsd.modifydb"))'  # 不登记进 LaunchServices，也就不登记扩展
PROFILE = "(version 1)(allow default)" + NO_REGISTRATION


def sandboxed(argv):
    """主程序的命令行套上只挡登记的沙箱。"""
    return ["/usr/bin/sandbox-exec", "-p", PROFILE, *[str(a) for a in argv]]


def registered_copies(app=None) -> set[str]:
    """只追踪被测包的扩展登记，保留装机和并发验收的其他副本。"""
    target = Path(app or os.environ.get("SOP_INSTALLED_APP") or "/Applications/Tempo.app")
    appex = (target / "Contents/PlugIns/TempoExtension.appex").resolve()
    out = subprocess.run(["pluginkit", "-m", "-A", "-D", "-v", "-i", EXTENSION],
                         capture_output=True, text=True, timeout=15, check=True).stdout
    found = {line.rsplit("\t", 1)[-1].strip() for line in out.splitlines() if "\t" in line}
    return {p for p in found if p and Path(p).resolve() == appex}


def registered_here(app: Path):
    """LaunchServices 里登记在这份包（含包内）的路径；读不了登记表返回 None（判不了，不当“没有”）。"""
    try:
        return ls_registered_under([app])
    except (OSError, RuntimeError, subprocess.SubprocessError):
        return None


def unregister(appex: str):
    subprocess.run(["pluginkit", "-r", appex], capture_output=True, timeout=15)
    subprocess.run([LSREGISTER, "-u", appex.split("/Contents/PlugIns/")[0]], capture_output=True, timeout=30)


class Guard:
    """with Guard(app) as g: …跑 sandboxed(...)…；出来后 g.added 是多登记的扩展（已注销），g.problem 不空就判失败。"""

    def __init__(self, app: Path):
        self.app = Path(app).resolve()
        self.added: list[str] = []
        self.app_left: list[str] | None = []
        self.problem = ""

    def __enter__(self):
        self.copies_before = registered_copies(self.app)
        self.here_before = registered_here(self.app)
        return self

    def __exit__(self, *exc):
        self.added = sorted(registered_copies(self.app) - self.copies_before)
        for appex in self.added:
            unregister(appex)
        here = registered_here(self.app)
        if here and self.here_before == []:
            subprocess.run([LSREGISTER, "-u", str(self.app)], capture_output=True, timeout=30)
            here = registered_here(self.app)
        self.app_left = None if self.here_before is None or here is None else ([] if self.here_before else here)
        problems = []
        if self.added:
            problems.append("多登记了扩展（已注销）：" + "、".join(self.added))
        if self.app_left is None:
            problems.append("读不了 LaunchServices 登记，判不了")
        elif self.app_left:
            problems.append("跑完留下了包的登记：" + "、".join(self.app_left[:5]))
        self.problem = "；".join(problems)
        return False
