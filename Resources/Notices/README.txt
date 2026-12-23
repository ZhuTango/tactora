方寸第三方对应源码 · Tactora third-party corresponding source

本包与同版本方寸安装包一同提供。请在空目录解压。词库原始文件在 input/，
代理内核源码、编译依赖及运行时源码在 mihomo/。各组件保留各自的授权条款。
应用源码和集成脚本可在 https://github.com/ZhuTango/tactora/releases
选择同版本标签获取。此包不包含用户配置、签名私钥或可选模型权重。

This archive accompanies the matching Tactora release. Extract into an empty
directory. For the host app and the complete integration scripts, use the
matching vX.Y.Z tag at https://github.com/ZhuTango/tactora/releases.
Each component retains its own terms. Refer to Resources/Proxy/NOTICE.txt,
Resources/InputMethod/NOTICE.txt and the individual license files.

Mihomo v1.19.35 (GNU GPL v3)

The upstream release metadata in mihomo/build-info.txt identifies the commit
and linked modules. The CI workflow copies public roots into an empty file
before building. That exact CA bundle is included here. The workflow uses
MetaCubeX Go 1.26.12 with CGO disabled. See mihomo/go/src and go/LICENSE
under mihomo for Go sources and terms. The upstream compiler package for
Linux x86-64 is available at the following address.
https://github.com/MetaCubeX/mihomo/releases/download/v1.19.35/toolchain.tar.gz
SHA-256 86e9a012af863f1c51f1fcff23582809427126f829dc2bd1ec0529534ce026e7

With that toolchain on PATH, run from this archive's root in a POSIX shell.

    tar -xzf mihomo/mihomo.tar.gz
    tar -xzf mihomo/vendor.tar.gz -C mihomo-1.19.35
    cp mihomo/ca-certificates.crt mihomo-1.19.35/component/ca/
    cd mihomo-1.19.35
    CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local \
      go build -mod=vendor -tags with_gvisor -trimpath \
      -ldflags "-extldflags --static -X 'github.com/metacubex/mihomo/constant.Version=v1.19.35' -X 'github.com/metacubex/mihomo/constant.BuildTime=Sat Dec 12 09:38:19 UTC 2026' -w -s -buildid="
    cd ..

The output is a standalone arm64 command. Git metadata and signing can
affect binary identity. The original upstream build steps are in
mihomo-1.19.35/.github/workflows/build.yml. Dependency notices accompany
the corresponding source files under mihomo-1.19.35/vendor.
libyaml-0.2.5.tar.gz is the separate parser source for scripts/proxy-flags.sh.

Rime dictionaries

Edit the input/ice, input/stroke and input/wanxiang tables or the schema templates
in Resources/InputMethod/Rime before rebuilding. The command below uses
Python 3 on macOS, the standard tar utility and the pinned macOS librime
deployer. It downloads and checks the deployer on the first run. The inputs
here are the source files consumed by the generator, without upstream
screenshots, Lua extensions or unrelated app data. Run from the archive root.

python3 - <<'PY'
from pathlib import Path
import runpy, shutil, subprocess, tempfile
recipe = runpy.run_path('scripts/prepare-ime.py')
(recipe['CACHE'] / 'archives').mkdir(parents=True, exist_ok=True)
deployer = recipe['fetch']('rime.tar.bz2')
with tempfile.TemporaryDirectory() as d:
    work = Path(d)
    for name in ('ice', 'stroke', 'wanxiang'):
        shutil.copytree(Path('input') / name, work / name)
    (work / 'rime').mkdir()
    subprocess.run(['tar', '-xf', deployer, '-C', work / 'rime'], check=True)
    recipe['generate'](work)
    shutil.copytree(work / 'prepared/build', 'rebuilt-dictionaries')
PY

The generated tables appear in rebuilt-dictionaries/. Use a new
output directory for each run. See input/ice/LICENSE for the Rime Ice GPL
terms, input/stroke/LICENSE and input/stroke/AUTHORS for Rime Stroke LGPL
terms and credits, and input/wanxiang/README.md for the Wanxiang CC BY 4.0
attribution.
