"""Build a fixed pair of offline dictionaries, without running upstream Lua."""
import concurrent.futures
import hashlib
import json
import math
import os
import platform
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / '.build/ime'
CONFIG = ROOT / 'Resources/InputMethod/Rime'
ARCHIVES = {
    'rime.tar.bz2': ('https://github.com/rime/librime/releases/download/1.19.0/rime-1.19.0-macOS-universal.tar.bz2',
                     'cf6ab85ebf5b4ac63db1ca227520e4d7c3a149601691f42d8cfa2872da956154'),
    'ice.tar.gz': ('https://codeload.github.com/iDvel/rime-ice/tar.gz/a324536f15d62f0f46315c4ee93f58d01d294342',
                   'ddcac42009c808af9dd9e193bf3857729c4bce07824a102527df218265280b15'),
    'stroke.tar.gz': ('https://codeload.github.com/rime/rime-stroke/tar.gz/f82e1d854e8bed022a743e6bbdeb798b6193ce07',
                      '81aa94e30ae6a81ec4e46bd65a7539ea577bc5b95933a02f45013e9ad1b3976b'),
    'wanxiang.zip': ('https://github.com/amzxyz/rime-wanxiang/releases/download/v18.4.1/rime-wanxiang-base.zip',
                     '505f97a4cf66fc53a309c94107e76cec276492d0539b81f5ae189421d842b6de'),
}

if platform.machine() == 'arm64':
    ARCHIVES['llama.tar.gz'] = (
        'https://github.com/ggml-org/llama.cpp/releases/download/b13598/llama-b13598-bin-macos-arm64.tar.gz',
        'f01bef18b55019669e17deb988bbc14b56b5efb300d2a01c4774ded8579d39c6')


def fetch(name):
    url, digest = ARCHIVES[name]
    archive = CACHE / 'archives' / name
    if not archive.is_file() or hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        with tempfile.NamedTemporaryFile(dir=archive.parent) as tmp:
            subprocess.run(['curl', '-fLsS', '--retry', '3', '--proto', '=https',
                            '--connect-timeout', '15', '--max-time', '300', url, '-o', tmp.name], check=True)
            if hashlib.sha256(Path(tmp.name).read_bytes()).hexdigest() != digest:
                raise ValueError('Unexpected checksum for ' + name)
            shutil.copyfile(tmp.name, archive)
    return archive


def spelling_data(ice, build):
    """Compile a bounded local model from the same pinned dictionary as Rime."""
    syllables, pairs, short, english, mixed = {}, {}, {}, {}, {}
    for name in ('8105', 'base'):
        with (ice / 'cn_dicts' / (name + '.dict.yaml')).open() as src:
            for line in src:
                fields = line.rstrip().split('\t')
                if line.startswith('#') or len(fields) < 3 or not fields[2].isdigit():
                    continue
                word, keys, freq = fields[0], fields[1].split(), int(fields[2])
                if not keys or not all(k.isascii() and k.isalpha() and 1 <= len(k) <= 6
                                       and k not in ('m', 'n', 'ng', 'hm', 'hng') for k in keys):
                    continue
                for key in keys:
                    syllables[key] = syllables.get(key, 0) + freq
                if len(keys) == 2:
                    pair = tuple(keys)
                    pairs[pair] = pairs.get(pair, 0) + freq
                if 3 <= len(keys) <= 10 and freq >= 20000:
                    code = ''.join(k[0] for k in keys)
                    short[code] = max((freq, word), short.get(code, (0, '')))
    for name in ('en.dict.yaml', 'en_ext.dict.yaml', 'cn_en.txt'):
        with (ice / 'en_dicts' / name).open() as src:
            for line in src:
                fields = line.rstrip().split('\t')
                if line.startswith('#') or len(fields) < 2:
                    continue
                word, code = fields[0], fields[1].lower()
                if not code.isascii() or not code.isalpha() or len(code) < 3:
                    continue
                if name == 'cn_en.txt':
                    mixed[code] = word
                elif word.lower() == code:
                    english[code] = word
    # One byte per transition. Only the small side tables require JSON decoding.
    codes = sorted(syllables)
    ids = {key: i for i, key in enumerate(codes)}
    weights = bytearray(len(codes)**2)
    for (left, right), freq in pairs.items():
        weights[ids[left] * len(codes) + ids[right]] = min(11, round(math.log2(1 + freq / 1000)))
    (build / 'syllables.bin').write_bytes(weights)
    (build / 'spelling.json').write_text(json.dumps({
        'codes': codes, 'short': {k: v[1] for k, v in short.items()},
        'english': english, 'mixed': mixed
    }, ensure_ascii=False, separators=(',', ':')))


def generate(work):
    data = work / 'data'
    data.mkdir()
    ice, wan = work / 'ice', work / 'wanxiang'
    for files, source in [(['rime_ice.dict.yaml', 'cn_dicts', 'melt_eng.dict.yaml',
                             'en_dicts', 'melt_eng.schema.yaml'], ice),
                          (['wanxiang.dict.yaml', 'dicts'], wan)]:
        for item in files:
            src = source / item
            (shutil.copytree if src.is_dir() else shutil.copyfile)(src, data / item)
    shutil.copyfile(CONFIG / 'default.yaml', data / 'default.yaml')
    template = (CONFIG / 'pinyin.yaml.in').read_text()
    for smart in (False, True):
        for flypy in (False, True):
            sid = ('smart' if smart else 'ice') + ('_flypy' if flypy else '')
            name = ('万象' if smart else '雾凇') + ('双拼' if flypy else '全拼')
            # Both Rime Ice schemas end with their speller rules. Wanxiang uses
            # syllables with tone marks, so normalize them before applying rules.
            source = 'double_pinyin_flypy' if flypy else 'rime_ice'
            rules = (ice / (source + '.schema.yaml')).read_text().split('\nspeller:\n')[1].split('  algebra:\n')[1]
            algebra = [line.split('  #')[0].rstrip() for line in rules.splitlines() if line.startswith('    - ')]
            if smart:
                algebra[:0] = ['    - xform/Ⅰ//', '    - xform/m[̄̀]/m/',
                               '    - xlit/āáǎàēéěèīíǐìōóǒòūúǔùüǖǘǚǜńňǹḿ/aaaaeeeeiiiioooouuuuvvvvvnnnm/']
            text = (template.replace('@ID@', sid).replace('@NAME@', name)
                    .replace('@DICTIONARY@', 'wanxiang' if smart else 'rime_ice')
                    .replace('@ALGEBRA@', '\n'.join(algebra)))
            if smart:
                grammar = (wan / 'wanxiang.schema.yaml').read_text().split('\ngrammar:\n')[1].split('\n\n')[0]
                text += '\ngrammar:\n' + grammar + '\n'
            (data / (sid + '.schema.yaml')).write_text(text)
    dist = work / 'rime/dist'
    (work / 'user').mkdir()
    build = data / 'build'
    build.mkdir()
    with (CACHE / 'deploy.log').open('w') as log:
        subprocess.run([dist / 'bin/rime_deployer', '--build', work / 'user', data, build],
                       cwd=work, stdout=log, stderr=subprocess.STDOUT, check=True,
                       env=dict(os.environ, DYLD_LIBRARY_PATH=str(dist / 'lib')))
    for name in ['ice', 'smart', 'ice_flypy', 'smart_flypy', 'melt_eng']:
        for ext in ['.prism.bin', '.schema.yaml']:
            if not (build / (name + ext)).is_file():
                raise RuntimeError('Missing ' + name + ext + ', see .build/ime/deploy.log')
    for name in ['rime_ice', 'wanxiang', 'melt_eng']:
        if not (build / (name + '.table.bin')).is_file():
            raise RuntimeError('Missing ' + name + ' dictionary')
    # The language model is optional. Select a distinct schema when it is
    # present so adding/removing it does not require rebuilding the dictionary.
    for sid in ['smart', 'smart_flypy']:
        schema = build / (sid + '.schema.yaml')
        text = schema.read_text()
        (build / (sid + '_model.schema.yaml')).write_text(
            text.replace('schema_id: ' + sid + '\n', 'schema_id: ' + sid + '_model\n'))
        lines = text.splitlines(keepends=True)
        start = lines.index('grammar:\n')
        end = next(i for i in range(start+1, len(lines)) if not lines[i].startswith(' '))
        schema.write_text(''.join(lines[:start] + lines[end:]))
    # Private schemas share the compiled public tables, including any optional
    # language model, but never attach a personal translator or user dictionary.
    for schema in list(build.glob('*.schema.yaml')):
        sid = schema.name.split('.')[0]
        if sid.startswith(('ice', 'smart')):
            text = schema.read_text().replace('schema_id: ' + sid + '\n', 'schema_id: ' + sid + '_private\n')
            text = text.replace('    - "table_translator@custom_phrase"\n', '')
            text = text.replace('enable_user_dict: true', 'enable_user_dict: false')
            if 'translator@custom_phrase' in text or 'enable_user_dict: true' in text:
                raise RuntimeError('Unexpected private schema structure')
            (build / (sid + '_private.schema.yaml')).write_text(text)
    spelling_data(ice, build)
    # Keep this as data, not a Rime simplifier. The IME presents optional
    # symbols separately from the engine's learned text candidates.
    shutil.copyfile(ice / 'opencc/emoji.txt', build / 'emoji.txt')
    generate_lookup_tables(ice / 'radical_pinyin.dict.yaml', work / 'stroke', build)
    out = work / 'prepared'
    out.mkdir()
    shutil.move(build, out / 'build')
    shutil.move(dist, out / 'dist')
    if (work / 'llama').exists():
        shutil.move(work / 'llama', out / 'llama')
    shutil.copyfile(ice / 'LICENSE', out / 'GPL-3.0.txt')


def generate_lookup_tables(source, stroke, build):
    # Upstream is already in frequency order. Keep full spellings ahead
    # of abbreviations. Swift can look up one row without loading a trie.
    full, short, rank = {}, {}, {}
    for row in source.read_text(encoding='utf-8').splitlines():
        fields = row.split('\t')
        if len(fields) < 2 or len(fields[0]) != 1 or row.startswith('#'):
            continue
        char, components = fields[0], fields[1].split("'")
        if not all(part.isascii() and part.isalpha() for part in components):
            continue
        rank.setdefault(char, len(rank))
        full.setdefault(''.join(components), {})[char] = None
        if len(components) > 1:
            short.setdefault(''.join(p[0] for p in components), {})[char] = None
    if '鑫' not in full.get('jinjinjin', {}) or len(full) < 30000:
        raise ValueError('Missing radical lookup data')
    for key, chars in short.items():
        full.setdefault(key, {}).update(chars)
    strokes = {}
    for row in (stroke / 'stroke.dict.yaml').read_text(encoding='utf-8').splitlines():
        fields = row.split('\t')
        if len(fields) < 2 or len(fields[0]) != 1 or not fields[1] or set(fields[1]) - set('hspnz'):
            continue
        strokes.setdefault(fields[1], {})[fields[0]] = None
    if '方' not in strokes.get('nhzp', {}) or len(strokes) < 30000:
        raise ValueError('Missing stroke lookup data')
    for name, entries in [('radicals', full), ('strokes', strokes)]:
        with (build / (name + '.tsv')).open('w', encoding='utf-8') as output:
            output.write('\n')
            for key in sorted(entries):
                chars = list(entries[key])
                if name == 'strokes':
                    chars.sort(key=lambda ch: rank.get(ch, len(rank)))
                output.write(key + '\t' + ''.join(chars) + '\n')
    for name in ['LICENSE', 'AUTHORS']:
        shutil.copyfile(stroke / name, build / ('stroke-' + name + '.txt'))


def main():
    (CACHE / 'archives').mkdir(parents=True, exist_ok=True)
    fingerprint = hashlib.sha256(Path(__file__).read_bytes())
    fingerprint.update(platform.machine().encode())
    for path in sorted(CONFIG.iterdir()):
        if path.is_file():
            fingerprint.update(path.read_bytes())
    target = CACHE / 'prepared'
    if (target / 'version').exists() and (target / 'version').read_text() == fingerprint.hexdigest():
        return
    with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
        work = Path(tmp)
        with concurrent.futures.ThreadPoolExecutor(3) as executor:
            for archive in executor.map(fetch, ARCHIVES):
                dest = work / archive.name.split('.')[0]
                dest.mkdir()
                args = ['--strip-components=1'] if dest.name in ('ice', 'llama', 'stroke') else []
                subprocess.run(['tar', '-xf', archive, '-C', dest, *args], check=True)
        generate(work)
        (work / 'prepared/version').write_text(fingerprint.hexdigest())
        if target.exists():
            shutil.rmtree(target)
        (work / 'prepared').rename(target)


if __name__ == '__main__':
    main()
