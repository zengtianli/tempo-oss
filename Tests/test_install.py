"""scripts/install.sh against a throwaway /Applications: a failed install leaves the previous copy in place."""
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/install.sh'
APPEX = 'Contents/PlugIns/TempoExtension.appex/Contents/Resources'


def bundle(path, version):
    (path / APPEX).mkdir(parents=True)
    (path / APPEX / 'manifest.json').write_text('{}')
    (path / 'version').write_text(version)


def install(tmp_path, fail=''):
    """Every command that reaches the system is a stub, HOME is temporary and /Applications is a folder in it."""
    home, stubs, applications = tmp_path / 'home', tmp_path / 'stubs', tmp_path / 'Applications'
    for folder in (home / '.Trash', stubs, applications, tmp_path / 'repo/scripts'):
        folder.mkdir(parents=True)
    dest, new, calls = applications / 'Tempo.app', tmp_path / 'new/Tempo.app', tmp_path / 'calls'
    bundle(dest, 'old')
    bundle(new, 'new')
    replace = home / 'Dev/tools/dev/lib/tools/macapp/app_replace.py'
    replace.parent.mkdir(parents=True)
    replace.write_text(f'import sys\nopen({str(calls)!r}, "a").write("replace " + sys.argv[1] + "\\n")\n')
    for name in ('codesign', 'pluginkit', 'defaults', 'lsregister', 'ditto'):
        body = 'echo 1'
        if name == 'ditto':  # a full disk: half a copy, then an error
            body = 'mkdir -p "$2"; exit 1' if fail == 'ditto' else 'cp -R "$1" "$2"'
        elif name == 'codesign' and fail == 'codesign':
            body = f'case "$*" in *"{dest}"*) exit 1;; esac'
        (stubs / name).write_text(f'#!/bin/bash\n{body}\n')
        (stubs / name).chmod(0o755)
    text = SCRIPT.read_text()
    lsregister = next(line for line in text.splitlines() if line.startswith('LSREGISTER='))
    text = text.replace(lsregister, f'LSREGISTER="{stubs}/lsregister"').replace('/Applications/Tempo.app', str(dest))
    script = tmp_path / 'repo/scripts/install.sh'
    script.write_text(text)
    env = {'HOME': str(home), 'PATH': f'{stubs}:/usr/bin:/bin', 'TMPDIR': str(tmp_path)}
    done = subprocess.run(['bash', str(script), str(new)], env=env, capture_output=True, text=True, timeout=60)
    return done, dest, calls.read_text().split('\n')[:-1], list(tmp_path.glob('tempo-replace*'))


@pytest.mark.parametrize('fail', ['ditto', 'codesign'])
def test_failed_install_puts_the_previous_copy_back_and_reopens_it(tmp_path, fail):
    done, dest, calls, left = install(tmp_path, fail)
    assert done.returncode == 1, done.stderr
    assert (dest / 'version').read_text() == 'old'
    assert calls == ['replace stop', 'replace reopen'] and not left
    assert 'previous copy is back' in done.stderr


def test_successful_install_replaces_the_copy_once(tmp_path):
    done, dest, calls, left = install(tmp_path)
    assert done.returncode == 0, done.stderr
    assert (dest / 'version').read_text() == 'new'
    assert (next((tmp_path / 'home/.Trash').glob('tempo-*/Tempo.app')) / 'version').read_text() == 'old'
    assert calls == ['replace stop', 'replace reopen'] and not left
