# Sourced from the project root by builds that include ProxyProfile.swift.
# Build only libyaml's parser. System/Homebrew binaries may require a newer
# macOS than the application. Keep an explicit local prefix override for CI.
prepare_proxy_yaml() (
    set -euo pipefail
    local version=0.2.5
    local digest=fa240dbf262be053f3898006d502d514936c818e422afdcf33921c63bed9bf2e
    local target="$(uname -m)-apple-macos13.0"
    mkdir -p "$yaml_prefix"
    cd "$yaml_prefix"
    local stage
    stage="$(mktemp -d ./prepare.XXXXXXXX)"
    trap 'rm -rf "$stage"' EXIT
    if [[ ! -f source.tar.gz ]] || ! echo "$digest  source.tar.gz" | shasum -a 256 -c - >/dev/null; then
        curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 120 \
            "https://github.com/yaml/libyaml/archive/refs/tags/$version.tar.gz" -o "$stage/source.tar.gz"
        echo "$digest  $stage/source.tar.gz" | shasum -a 256 -c - >/dev/null
        mv "$stage/source.tar.gz" source.tar.gz
    fi
    if [[ -f checksums ]] && shasum -a 256 -c checksums >/dev/null 2>&1; then return; fi
    tar -xzf source.tar.gz -C "$stage" --strip-components=1
    (
        cd "$stage"
        xcrun clang -O2 -target "$target" -Iinclude -DYAML_VERSION_MAJOR=0 -DYAML_VERSION_MINOR=2 \
            -DYAML_VERSION_PATCH=5 -DYAML_VERSION_STRING='"0.2.5"' -c src/{api,parser,scanner,reader}.c
        xcrun ar rcs libyaml.a api.o parser.o scanner.o reader.o
    )
    mkdir -p include lib
    mv "$stage/include/yaml.h" include/yaml.h
    mv "$stage/libyaml.a" lib/libyaml.a
    shasum -a 256 include/yaml.h lib/libyaml.a > "$stage/checksums"
    mv "$stage/checksums" checksums
)

yaml_prefix="${LIBYAML_PREFIX:-$PWD/.build/libyaml-0.2.5-$(uname -m)-macos13}"
if [[ -z "${LIBYAML_PREFIX:-}" ]]; then prepare_proxy_yaml; fi
if [[ ! -f "$yaml_prefix/lib/libyaml.a" || ! -f "$yaml_prefix/include/yaml.h" ]]; then
    echo '找不到 libyaml 头文件和静态库，请检查 LIBYAML_PREFIX。' >&2
    exit 1
fi
proxy_flags=(-I Sources/ProxyYAML -Xcc "-I$yaml_prefix/include" "$yaml_prefix/lib/libyaml.a")
