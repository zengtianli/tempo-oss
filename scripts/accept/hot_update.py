"""Run the native settings view with real imported data and an earlier release with that same store."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import uuid

from extension_guard import Guard, sandboxed
from product_basics import ROOT, sha, verify_product, write


def command(app, args, env):
    resources = app / 'Contents/PlugIns/TempoExtension.appex/Contents/Resources'
    return subprocess.run(sandboxed([app / 'Contents/MacOS/Tempo', *args]),
                          env={**env, 'TEMPO_RESOURCES': str(resources)}, check=True,
                          capture_output=True, text=True, timeout=45).stdout


def native_labels(app, env, directory):
    command(app, ['--l10n-self-test', '-AppleLanguages', '(en)'],
            {**env, 'TEMPO_L10N_OUT': str(directory), 'TEMPO_L10N_LANGUAGE': 'en'})
    rendered = json.loads((directory / 'native.json').read_text())
    if not (rendered['ok'] and rendered['never_visible_or_key'] and rendered['activation_prohibited']):
        raise ValueError('设置页离屏检查失败')
    return rendered['settings_strings']


def exercise(app, source, env, work, raw):
    checks = raw['checks']
    report = json.loads((source / 'release/public.json').read_text())
    legacy = source / 'build/release' / report['version'] / 'app/Tempo.app'
    legacy_sha = sha(legacy / 'Contents/MacOS/Tempo')
    if legacy_sha != report['executable_sha256'] or legacy_sha == sha(app / 'Contents/MacOS/Tempo'):
        raise ValueError('留存的早期公开客户端必须匹配发行回执且与被测客户端不同')
    raw['legacy'] = {'version': report['version'], 'build': report['build'], 'sha256': legacy_sha}
    incoming = work / 'tempo.json'
    cfg = {'speed': 1.75}

    def apply():
        write(incoming, cfg)
        result = json.loads(command(app, ['import', str(incoming), '--json'], env))
        if not result.get('ok') or result['settings']['speed'] != cfg['speed']:
            raise ValueError('tempo import 没有应用隔离输入')

    apply()
    base = native_labels(app, env, work / 'base')
    edited = {'playback.speed': 'Playback speed guidance from the local configuration.',
              'playback.keys': 'Media shortcut guidance from the local configuration.'}
    cfg['ui'] = {'en': {'copy': edited}}
    apply()
    visible = native_labels(app, env, work / 'override')
    checks['override'] = all(value not in base and value in visible for value in edited.values())
    old = json.loads(command(legacy, ['show', '--json'], env))
    checks['legacy_client'] = (old['ok'] and old['settings']['speed'] == cfg['speed']
                               and old['settings']['ui'] == cfg['ui'])
    raw['legacy']['settings'] = {'speed': old['settings']['speed'], 'ui': old['settings']['ui']}
    cfg['ui']['en']['copy'] = ['malformed']
    apply()
    fallback = native_labels(app, env, work / 'fallback')
    raw['rendered'] = {k: labels for k, labels in [('bundled', base), ('override', visible), ('fallback', fallback)]}
    raw['fallback_speed'] = json.loads(command(app, ['show', '--json'], env))['settings']['speed']
    checks['malformed_fallback'] = (raw['fallback_speed'] == cfg['speed'] and fallback == base
                                    and all(value not in fallback for value in edited.values()))


def main():
    source = Path(os.environ.get('SOP_SOURCE_REPO', ROOT)).resolve()
    out = Path(os.environ.get('SOP_OUT_DIR', source / 'build/accept/hot-update')).resolve()
    candidate = source / 'build/product-basics/Tempo.app'
    app = Path(os.environ.get('SOP_INSTALLED_APP') or candidate).resolve()
    receipt = os.environ.get('SOP_BUILD_RECEIPT')
    if not receipt and app == candidate:
        receipt = source / 'build/accept/candidate-receipt.json'
    checks = dict(override=False, malformed_fallback=False, legacy_client=False)
    raw = {'app_id': 'tempo', 'method': 'real_product', 'checks': checks}
    try:
        raw['binding'], _, _ = verify_product(app, Path(receipt) if receipt else None)
        with tempfile.TemporaryDirectory(prefix='tempo-hot-') as directory, Guard(app) as guard:
            work = Path(directory)
            store = work / 'LocalStorage.db'
            with sqlite3.connect(store) as db:
                db.execute('PRAGMA user_version=2')
                db.execute('CREATE TABLE extension_storage (key TEXT PRIMARY KEY, value TEXT)')
            env = dict(os.environ, HOME=directory, CFFIXED_USER_HOME=directory, TEMPO_STORE=str(store),
                       TEMPO_BASICS_SUITE='test.tempo.hot.' + uuid.uuid4().hex, TEMPO_NO_WINDOW='1',
                       APP_LIFECYCLE_SUPPORT_DIR=str(work / 'support'), APP_LIFECYCLE_CLOUD_DIR=str(work / 'cloud'),
                       TEMPO_REMOTE_DIR=str(work / 'remote'), TEMPO_REMOTE_TAG=uuid.uuid4().hex,
                       APP_LIFECYCLE_NO_RELAUNCH='1', TEMPO_REEXEC='1', APP_LIFECYCLE_LANGUAGE='en')
            exercise(app, source, env, work, raw)
        if guard.problem:
            raise ValueError(guard.problem)
    except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as exc:
        raw['error'] = str(exc)
        if isinstance(exc, subprocess.CalledProcessError):
            raw['error'] += ' ' + (exc.stderr or '')[-1000:]
    ok = 'error' not in raw and all(checks.values())
    original = out / 'hot_update.checks.json'
    write(original, raw)
    summary = ('配置说明可离线更新、损坏回落，留存公开客户端能读同一份新数据。' if ok
               else '设置数据热更新验收失败：' + raw.get('error', str(checks)))
    write(out / 'hot_update.detail.json', dict(app_id='tempo', summary=summary, checks=checks,
          evidence=str(original), evidence_sha256=sha(original)))
    print(summary)
    return 0 if ok else 1


if __name__ == '__main__':
    raise SystemExit(main())
