"""Assemble the public corresponding-source asset after preparing an arm64 build."""
import gzip
import hashlib
import io
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / '.build/notices'
DIST = ROOT / 'dist'
RELEASE = 'https://api.github.com/repos/MetaCubeX/mihomo/releases/assets/'
MIHOMO = 'https://codeload.github.com/MetaCubeX/mihomo/tar.gz/refs/tags/v1.19.35'
REVISION = 'af0c8cd6fe314e01cad8bb6bfbe3df717262a1a0'
ICE = 'rime-ice-a324536f15d62f0f46315c4ee93f58d01d294342/'
# Only include the reviewed inputs below. No user dictionaries, logs, keys,
# machine-specific paths, signed binaries or repository-wide directory copies.
FILES = (
    'Resources/Proxy/NOTICE.txt', 'Resources/Proxy/Mihomo-GPL-3.0.txt',
    'Resources/Proxy/libyaml-MIT.txt', 'Resources/InputMethod/NOTICE.txt',
    'Resources/InputMethod/Apache-2.0.txt', 'Resources/InputMethod/BSD-Rime.txt',
    'Resources/InputMethod/Rime/default.yaml', 'Resources/InputMethod/Rime/pinyin.yaml.in',
    'scripts/prepare-ime.py', 'scripts/proxy-flags.sh', 'scripts/prepare-mihomo.sh',
    'scripts/build-ime.sh', 'scripts/package-notices.py',
)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def checked(path, checksum, url=None):
    if url and (not path.is_file() or digest(path.read_bytes()) != checksum):
        with tempfile.TemporaryDirectory(dir=CACHE) as directory:
            stage = Path(directory) / path.name
            subprocess.run(['curl', '-fsSL', '--proto', '=https', '--proto-redir', '=https',
                            '--retry', '3', '--connect-timeout', '15', '--max-time', '300',
                            '-H', 'Accept: application/octet-stream', url, '-o', stage], check=True)
            if digest(stage.read_bytes()) != checksum:
                raise ValueError(f'Unexpected download for {path.name}')
            stage.replace(path)
            return path.read_bytes()
    data = path.read_bytes()
    if digest(data) != checksum:
        raise ValueError(f'Checksum mismatch for {path.name}')
    return data


def add(archive, name, data, mode=0o644):
    item = tarfile.TarInfo(name)
    item.size = len(data)
    item.mode = mode
    archive.addfile(item, io.BytesIO(data))


def proxy_sources(out):
    source = checked(CACHE / 'mihomo.tar.gz',
        'e12ba99db5c0d551c32d1701e86e06827942c2e87e675570cdcffacc08fa5647', MIHOMO)
    vendor = checked(CACHE / 'vendor.tar.gz',
        '656ef72051b6a7580e260c72574843489ee8fcb454bacfefdd32f92609916da6', RELEASE + '869492329')
    chain = checked(CACHE / 'toolchain.tar.gz',
        '86e9a012af863f1c51f1fcff23582809427126f829dc2bd1ec0529534ce026e7', RELEASE + '869492320')
    binary = gzip.decompress(checked(ROOT / '.build/mihomo/mihomo.gz',
        '82964a173f0c8741e22cf361dd9b78da1e8840c02ec0a1af6b5aa849a684aed7'))
    start = binary.index(b'path\tgithub.com/metacubex/mihomo\n')
    end = binary.index(b'\n', binary.index(b'build\tvcs.modified=', start)) + 1
    metadata = binary[start:end]
    if ('vcs.revision=' + REVISION).encode() not in metadata or REVISION.encode() not in gzip.decompress(source)[:1024]:
        raise ValueError('Mihomo source does not match the binary revision')
    with tarfile.open(fileobj=io.BytesIO(vendor)) as files:
        modules = files.extractfile('vendor/modules.txt').read()
        for row in metadata.splitlines():
            if row.startswith((b'dep\t', b'=>\t')) and b' '.join(row.split()[1:3]) not in modules:
                raise ValueError('Missing Mihomo dependency ' + row.decode())
    # Upstream replaces the empty go:embed file in CI. Use the exact public
    # bundle from this checksum-pinned release, never the local system store.
    certs = next(block for block in re.findall(
        rb'(?:-----BEGIN CERTIFICATE-----\n[A-Za-z0-9/+=\n]+-----END CERTIFICATE-----\n)+', binary)
        if digest(block) == '27d413297de224e5934b43bc8232649295c8987ba71679f0259de8c665790698')
    add(out, 'mihomo/ca-certificates.crt', certs)
    add(out, 'mihomo/build-info.txt', metadata)
    add(out, 'mihomo/mihomo.tar.gz', source)
    add(out, 'mihomo/vendor.tar.gz', vendor)
    # The release's custom Go runtime is linked into the core. Keep its
    # sources and notices without redistributing Linux compiler binaries.
    with tarfile.open(fileobj=io.BytesIO(chain)) as files:
        for member in files:
            name = member.name.removeprefix('./')
            if member.isfile() and (name.startswith('go/src/') or name in
                                    ('go/LICENSE', 'go/PATENTS', 'go/VERSION', 'go/README.md', 'go/go.env')):
                add(out, 'mihomo/' + name, files.extractfile(member).read(), member.mode & 0o755)
    add(out, 'libyaml-0.2.5.tar.gz', checked(ROOT / '.build/libyaml-0.2.5-arm64-macos13/source.tar.gz',
        'fa240dbf262be053f3898006d502d514936c818e422afdcf33921c63bed9bf2e'))


def ime_sources(out):
    cache = ROOT / '.build/ime/archives'
    ice = checked(cache / 'ice.tar.gz', 'ddcac42009c808af9dd9e193bf3857729c4bce07824a102527df218265280b15')
    stroke = checked(cache / 'stroke.tar.gz', '81aa94e30ae6a81ec4e46bd65a7539ea577bc5b95933a02f45013e9ad1b3976b')
    with tarfile.open(fileobj=io.BytesIO(stroke)) as files:
        for member in files:
            name = member.name.partition('/')[2]
            if member.isfile() and name in ('stroke.dict.yaml', 'LICENSE', 'AUTHORS', 'README.md'):
                add(out, 'input/stroke/' + name, files.extractfile(member).read())
    wan = checked(cache / 'wanxiang.zip', '505f97a4cf66fc53a309c94107e76cec276492d0539b81f5ae189421d842b6de')
    llama = checked(cache / 'llama.tar.gz', 'f01bef18b55019669e17deb988bbc14b56b5efb300d2a01c4774ded8579d39c6')
    with tarfile.open(fileobj=io.BytesIO(ice)) as files:
        for member in files:
            name = member.name.removeprefix(ICE)
            if member.isfile() and (name.startswith(('cn_dicts/', 'en_dicts/')) or name in
                                    ('LICENSE', 'README.md', 'opencc/emoji.txt', 'others/emoji-map.txt',
                                     'rime_ice.dict.yaml', 'melt_eng.dict.yaml', 'radical_pinyin.dict.yaml',
                                     'melt_eng.schema.yaml', 'rime_ice.schema.yaml', 'double_pinyin_flypy.schema.yaml')):
                add(out, 'input/ice/' + name, files.extractfile(member).read())
    with zipfile.ZipFile(io.BytesIO(wan)) as files:
        for name in files.namelist():
            if name in ('README.md', 'wanxiang.dict.yaml', 'wanxiang.schema.yaml') or (
                    name.startswith('dicts/') and name.endswith('.dict.yaml')):
                add(out, 'input/wanxiang/' + name, files.read(name))
    with tarfile.open(fileobj=io.BytesIO(llama)) as files:
        add(out, 'input/llama.cpp-LICENSE.txt', files.extractfile('llama-b13598/LICENSE').read())


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    DIST.mkdir(exist_ok=True)
    version = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())['CFBundleShortVersionString']
    target = DIST / f'Tactora-{version}-sources.tar.gz'
    with tempfile.TemporaryDirectory(dir=DIST) as work:
        asset = Path(work) / target.name
        with asset.open('wb') as raw, gzip.GzipFile('', 'wb', fileobj=raw, mtime=0, compresslevel=6) as gz:
            with tarfile.open(fileobj=gz, mode='w|') as archive:
                add(archive, 'README.txt', (ROOT / 'Resources/Notices/README.txt').read_bytes())
                for name in FILES:
                    add(archive, name, (ROOT / name).read_bytes())
                proxy_sources(archive)
                ime_sources(archive)
        asset.replace(target)
    manifest = digest(target.read_bytes()) + '  ' + target.name + '\n'
    target.with_name(target.name + '.sha256').write_text(manifest)
    print(manifest, end='')


if __name__ == '__main__':
    main()
