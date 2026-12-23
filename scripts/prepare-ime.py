"""Build a fixed pair of offline dictionaries, without running upstream Lua."""
import concurrent.futures
import hashlib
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
    # Keep this as data, not a Rime simplifier. The IME presents optional
    # symbols separately from the engine's learned text candidates.
    shutil.copyfile(ice / 'opencc/emoji.txt', build / 'emoji.txt')
    out = work / 'prepared'
    out.mkdir()
    shutil.move(build, out / 'build')
    shutil.move(dist, out / 'dist')
    if (work / 'llama').exists():
        shutil.move(work / 'llama', out / 'llama')
    shutil.copyfile(ice / 'LICENSE', out / 'GPL-3.0.txt')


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
                args = ['--strip-components=1'] if dest.name in ('ice', 'llama') else []
                subprocess.run(['tar', '-xf', archive, '-C', dest, *args], check=True)
        generate(work)
        (work / 'prepared/version').write_text(fingerprint.hexdigest())
        if target.exists():
            shutil.rmtree(target)
        (work / 'prepared').rename(target)


if __name__ == '__main__':
    main()
