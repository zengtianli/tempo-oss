"""Run the shared Mac lane against the candidate container without registering its Safari extension."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--screenshot", type=Path)
    args = parser.parse_args()
    candidate = Path(os.environ["SOP_INSTALLED_APP"]).resolve(strict=True)
    # sim_lane deep-signs and opens its own copy. Do not hand LaunchServices a second extension.
    with tempfile.TemporaryDirectory(prefix="tempo-container-") as scratch:
        container = Path(scratch) / candidate.name
        shutil.copytree(candidate, container, symlinks=True, ignore=shutil.ignore_patterns("PlugIns"))
        if args.screenshot:
            lane = Path.home() / "Dev/tools/dev/lib/tools/macapp/ios/sim_lane.py"
            command = [lane, "run", "--platform", "mac", "--app", container,
                       "--screenshot", args.screenshot, "--json"]
        else:
            command = [Path.home() / "Apps/chapter/engine/acceptors/ax_names.py"]
        return subprocess.run([sys.executable, *command],
                              env={**os.environ, "SOP_INSTALLED_APP": str(container)}).returncode


if __name__ == "__main__":
    sys.exit(main())
