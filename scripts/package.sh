#!/bin/sh
# Usage: sh scripts/package.sh VERSION ZIG_TARGET NATIVE_TARGET
set -eu
version=$1
target=$2
native=$3
case "$target" in
    x86_64-linux-musl|aarch64-linux-musl|x86_64-macos|aarch64-macos) ;;
    *) echo "Unsupported target $target" >&2; exit 2 ;;
esac
name="zk-$version-$target"
stage="zig-out/packages/$name"
mkdir -p "$stage" dist
zig build -Dtarget="$target" -Doptimize=small --prefix "$stage"
cp README.md "$stage/"
thrawn=$(awk -F'"' '/.hash = "thrawn-/ {print $2}' build.zig.zon)
cp "zig-pkg/$thrawn/LICENSE" "$stage/THRAWN-LICENSE"
cli="zig-out/packages/zk-$version-$native/bin/zk"
mkdir -p "$stage/completions"
"$cli" completion bash > "$stage/completions/zk.bash"
"$cli" completion zsh > "$stage/completions/_zk"
"$cli" completion fish > "$stage/completions/zk.fish"
if [ "$target" = "$native" ]; then
    test "$("$stage/bin/zk" --version)" = "zk $version"
    while IFS= read -r suite; do
        sh "tests/$suite.sh" "$stage/bin/zk" </dev/null
    done < tests/standalone.txt
fi
COPYFILE_DISABLE=1 tar -czf "dist/$name.tar.gz" -C zig-out/packages "$name"
