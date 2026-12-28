"""Runtime English UI guard. Regenerate with scripts/accept/localization.py after UI changes."""
import importlib.util
import json
import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'perf/acceptance/l10n'


def renderer():
    spec = importlib.util.spec_from_file_location('tempo_l10n', ROOT / 'scripts/accept/localization.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def check_english_view(out, view, current_source):
    """Three outcomes, kept apart:

    - the recorded render is wrong (Chinese left, clipping, wrong language): AssertionError, a real defect. It is
      checked first, so an out-of-date receipt cannot hide it;
    - the recorded render is fine but was made from other UI sources than today's: xfail 'L10N_RECEIPT_STALE'. Nothing
      is known to be broken; the screenshots have to be taken again (scripts/accept/localization.py against a build of
      the current source), which is a separate, owner-requested step. It never counts as passed, and
      `pytest --runxfail` turns it into a failure for a run that must have current evidence;
    - fine and current: passes.
    """
    receipt = json.loads((out / 'receipt.json').read_text())
    result = json.loads((out / 'en' / f'{view}.json').read_text())
    assert result['language'] == 'en', 'An English launch must actually load English resources'
    assert result['ok'] and not result['remaining'], result
    if view == 'native':
        assert result['never_visible_or_key'] and result['activation_prohibited']
        assert not result['catalog_remaining']
    else:
        assert not result['clipping'] and not result['missing']
        assert result['invalidImportShowsError']
    if receipt['source_sha256'] != current_source:
        reason = (f"L10N_RECEIPT_STALE: {out.name}/receipt.json was rendered from UI sources {receipt['source_sha256'][:12]} "
                  f"(app {receipt.get('version')} ({receipt.get('build')}), binary {str(receipt.get('binary_sha256'))[:12]}); "
                  f"the sources are now {current_source[:12]}. The recorded render itself is clean; re-render with "
                  "scripts/accept/localization.py to conclude for the current UI")
        pytest.xfail(reason)
        raise AssertionError(reason)  # reached with --runxfail, where pytest.xfail() does nothing


@pytest.mark.parametrize('view', ['native', 'popup', 'popup-settings', 'popup-settings-dark'])
def test_english_primary_views_have_no_remaining_chinese(view):
    if not (OUT / 'receipt.json').is_file():
        pytest.skip('Bilingual runtime rendering pending: run scripts/accept/localization.py after the build slot is available')
    check_english_view(OUT, view, renderer().source_digest())


def recorded(tmp_path, source, **native):
    out = tmp_path / 'l10n'
    (out / 'en').mkdir(parents=True)
    (out / 'receipt.json').write_text(json.dumps({'source_sha256': source, 'version': '0.1.5', 'build': '9', 'binary_sha256': 'b' * 64}))
    (out / 'en/native.json').write_text(json.dumps({
        'language': 'en', 'ok': True, 'remaining': [], 'never_visible_or_key': True, 'activation_prohibited': True,
        'catalog_remaining': [], **native}))
    return out


def test_stale_receipt_is_neither_passed_nor_reported_as_a_broken_ui(tmp_path, request):
    out = recorded(tmp_path, 'a' * 64)
    check_english_view(out, 'native', 'a' * 64)  # current and clean: passes
    strict = request.config.getoption('runxfail')
    with pytest.raises(AssertionError if strict else pytest.xfail.Exception, match='L10N_RECEIPT_STALE'):
        check_english_view(out, 'native', 'c' * 64)


@pytest.mark.parametrize('source', ['a' * 64, 'c' * 64])
def test_broken_render_fails_whether_or_not_the_receipt_is_current(tmp_path, source):
    out = recorded(tmp_path, source, ok=False, remaining=['倍速设置'])
    with pytest.raises(AssertionError) as caught:
        check_english_view(out, 'native', 'a' * 64)
    assert 'L10N_RECEIPT_STALE' not in str(caught.value)


def test_primary_view_has_no_unlocalized_chinese_fallback():
    # Covers a newly added SwiftUI literal omitted from the Catalog; CLI text is outside ContentView.
    view = (ROOT / 'App/TempoApp.swift').read_text().split('struct ContentView: View {', 1)[1]
    view = re.sub(r'//[^\n]*', '', view).replace('倍速', '')
    assert not re.search(r'[\u3400-\u9fff]', view)
    catalogs = [ROOT / 'App/Localizable.xcstrings', ROOT / 'App/InfoPlist.xcstrings', ROOT / 'Extension/InfoPlist.xcstrings']
    for path in catalogs:
        catalog = json.loads(path.read_text())
        assert catalog['sourceLanguage'] == 'en'
        for key, entry in catalog['strings'].items():
            for language in ('en', 'zh-Hans'):
                value = entry['localizations'][language]['stringUnit']['value']
                assert value.strip(), (path, key, language)
                if language == 'en':
                    assert not re.search(r'[\u3400-\u9fff]', value.replace('倍速', '')), (path, key, value)


@pytest.mark.parametrize('view', ['native', 'popup', 'popup-settings'])
def test_simplified_chinese_still_resolves_to_chinese(view):
    if not (OUT / 'receipt.json').is_file():
        pytest.skip('Bilingual runtime rendering pending: run scripts/accept/localization.py after the build slot is available')
    result = json.loads((OUT / 'zh-Hans' / f'{view}.json').read_text())
    assert result['language'] == 'zh-Hans', 'A Chinese launch must actually load Simplified Chinese resources'
    assert result['ok'], result
    if view == 'native':
        assert result['chinese_resolves']
        assert re.search(r'[㐀-鿿]', ''.join(result['resolved_catalog']))
    else:
        assert re.search(r'[㐀-鿿]', ''.join(s for state in result['states'] for s in state['strings']))


def test_flat_screenshot_sets_exist():
    if not (OUT / 'receipt.json').is_file():
        pytest.skip('Bilingual runtime rendering pending')
    en = sorted(p.name[3:] for p in OUT.glob('en-*.png'))
    zh = sorted(p.name[3:] for p in OUT.glob('zh-*.png'))
    assert en and en == zh
    for screen in ('main-enabled.png', 'product-settings.png', 'product-settings-error.png',
                   'lifecycle-settings-light.png', 'main-recovery.png'):
        assert screen in en
