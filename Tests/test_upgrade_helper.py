"""The upgrade helper (the replace.sh text inside App/AppLifecycleUI.swift), run for real in a temporary folder.

Nothing is compiled, no app is launched and /Applications and the Trash are not touched: `open` is replaced by a stand-in
that starts a small process from the installed path, the way a launched app shows up in `ps`.
"""
from pathlib import Path
import os
import plistlib
import re
import shutil
import signal
import subprocess
import textwrap

import pytest

ROOT = Path(__file__).resolve().parents[1]
IDENTIFIER = 'test.tianli.upgrade'


def helper(opener):
    source = (ROOT / 'App/AppLifecycleUI.swift').read_text(encoding='utf-8')
    body = re.search(r'let body = """\n(        #!/bin/bash\n.*?)\n        """', source, re.S).group(1)
    assert '\\' not in body, 'the script now has Swift escapes: undo them here'
    assert '/usr/bin/open' in body
    return textwrap.dedent(body).replace('/usr/bin/open', f'"{opener}"') + '\n'


def bundle(path, build):
    """The executable is a copy of bash, so that it can also play the command that asks for the upgrade."""
    binary = path / 'Contents/MacOS/Fixture'
    binary.parent.mkdir(parents=True)
    shutil.copyfile('/bin/bash', binary)
    binary.chmod(0o755)
    (path / 'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': IDENTIFIER, 'CFBundleExecutable': 'Fixture', 'CFBundlePackageType': 'APPL',
        'CFBundleShortVersionString': '1.0', 'CFBundleVersion': str(build)}))
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(path)], check=True, capture_output=True, timeout=60)


def upgrade(root, launched='', relaunch=False, spoil=lambda source: None):
    """One replacement asked for by the installed app's own executable, as `tempo update install` does.

    `launched` is what the new version does once opened. Returns (exit code, names beside the app, installed build).
    """
    installed, task = root / 'installed', root / 'app-upgrade-0F0F'
    target, source = installed / 'Fixture.app', task / 'expanded/Fixture.app'
    bundle(target, 1)
    bundle(source, 2)
    spoil(source)
    pids, opener = root / 'pids', root / 'open'
    # Only the new version is started; reopening the old one after a rollback is recorded and nothing more.
    opener.write_text(textwrap.dedent(f'''\
        #!/bin/bash
        app="${{@: -1}}"
        build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")"
        echo "$build" >> "{root}/opened"
        if [ "$build" = 2 ]; then
          "$app/Contents/MacOS/Fixture" -c '{launched or ":"}' </dev/null >/dev/null 2>&1 &
          echo $! >> "{pids}"
        fi
        '''))
    opener.chmod(0o755)
    script = task / 'replace.sh'
    script.write_text(helper(opener), encoding='utf-8')
    arguments = ['0', source, target, task, root / 'backups/Fixture.app', '1' if relaunch else '0', IDENTIFIER, '1.0', '2',
                 root / 'trash', '0', '0', '', '']
    try:
        done = subprocess.run(
            [str(target / 'Contents/MacOS/Fixture'), '-c', '/bin/bash "$@"; exit $?', 'fixture', str(script), *map(str, arguments)],
            capture_output=True, text=True, timeout=90)
    finally:
        for pid in pids.read_text().split() if pids.exists() else []:
            try:
                os.kill(int(pid), signal.SIGKILL)
            except ProcessLookupError:
                pass
    build = plistlib.loads((target / 'Contents/Info.plist').read_bytes())['CFBundleVersion']
    return done.returncode, sorted(p.name for p in installed.iterdir()), build


# `:` keeps bash from replacing itself with sleep, so the process stays at the installed path.
STAYS = 'sleep 60; :'


def test_new_version_that_stays_up_is_kept(tmp_path):
    assert upgrade(tmp_path, STAYS, relaunch=True) == (0, ['Fixture.app'], '2')


@pytest.mark.parametrize('launched', ['exit 1', 'sleep 1; exit 1'], ids=['at once', 'after a second'])
def test_new_version_that_quits_is_rolled_back(tmp_path, launched):
    assert upgrade(tmp_path, launched, relaunch=True) == (1, ['Fixture.app'], '1')
    assert (tmp_path / 'opened').read_text().split() == ['2', '1'], 'the old version is opened again'


def test_copy_that_fails_verification_is_removed(tmp_path):
    def spoil(source):
        with (source / 'Contents/Info.plist').open('ab') as f:
            f.write(b'\n')
    assert upgrade(tmp_path, spoil=spoil) == (1, ['Fixture.app'], '1')


@pytest.mark.skipif(os.geteuid() == 0, reason='root can read every file')
def test_copy_that_stops_halfway_is_removed(tmp_path):
    def spoil(source):
        (source / 'Contents/unreadable').write_text('x')
        (source / 'Contents/unreadable').chmod(0)
    status, names, build = upgrade(tmp_path, spoil=spoil)
    assert status != 0 and names == ['Fixture.app'] and build == '1'
