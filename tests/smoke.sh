#!/bin/sh
# Run from the repository root with sh tests/smoke.sh [path/to/zk].
set -eu
unset ZK_CONFIG XDG_CONFIG_HOME

binary=${1:-./zig-out/bin/zk}
case "$binary" in /*) ;; *) binary="$PWD/$binary" ;; esac
[ -x "$binary" ] || { echo "Missing executable: $binary" >&2; exit 1; }
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-smoke.XXXXXXXX")
case "$home" in /*) ;; *) home="$PWD/$home" ;; esac
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
export HOME="$home" ZK_VAULT="$home/nv" PATH="$home/.local/bin:$PATH"
export EDITOR=false VISUAL=false
mkdir -p "$HOME/.local/bin"
ln -s "$binary" "$HOME/.local/bin/zk"

fail() { printf '%s\n%s\n' "$1" "${out:-}" >&2; exit 1; }
run() {
    command_line="zk $*"
    out=$(zk "$@") || fail "Failed: $command_line"
}
has() {
    case "$out" in *"$1"*) ;; *) fail "$command_line should contain '$1'" ;; esac
}
lacks() {
    case "$out" in *"$1"*) fail "$command_line should omit '$1'" ;; esac
}
reject() {
    if out=$(zk "$@" 2>&1); then fail "Unexpected success: zk $*"; fi
}

reject doctor
[ ! -e "$ZK_VAULT" ] || fail 'Read-only doctor created a vault'
run doctor --fix
run doctor
run new --no-edit --title='AWS storage' --tags='cloud, one'
set -- "$ZK_VAULT"/*.md
[ "$#" -eq 1 ] && [ -f "$1" ] || fail 'Expected one new note'
out=$(cat "$1")
has 'id: "'
has 'title: "AWS storage"'
has 'date: "'
has 'tags: ['
has '"cloud"'
has '"one"'

cd "$ZK_VAULT"
cat >target.md <<'EOF'
---
id: "5af332eq3234sdr44"
title: "Orchard plan"
date: "2026-10-12T12:00:00.000Z"
tags: ["one", "two"]
---
one two three apple
- [ ] Pick fruit
- [x] Plant trees
EOF
cat >source.md <<'EOF'
---
id: "summer"
title: "Summer review"
date: "2026-07-01T12:00:00.000Z"
tags: ["one"]
---
one two three apple [[5af332eq3234sdr44]]
EOF

run index
run search aws
has 'AWS storage'
run search --month october --keys='one, two, three'
has 'Orchard plan'
lacks 'Summer review'
run search --year=2026 --tag='one, two' --key=apple
has 'Orchard plan'
lacks 'Summer review'
run search --id=5af332eq3234sdr44 --backlinks
has 'Summer review'
reject search --month notamonth
reject search --backlinks
run tasks
has 'Pick fruit'
has 'Plant trees'
run tasks --open
has 'Pick fruit'
lacks 'Plant trees'
reject tasks --open --done
run tasks --done
has 'Plant trees'
lacks 'Pick fruit'

printf '\nPomegranate\n' >>target.md
run search pomegranate
has 'Orchard plan'
mv target.md renamed.md
run search --id=5af332eq3234sdr44 --backlinks
has 'Summer review'
run index --rebuild
run search pomegranate
has 'Orchard plan'
rm renamed.md
run search pomegranate
lacks 'Orchard plan'
run tasks
lacks 'Pick fruit'
# Nested notes, duplicate IDs and hidden or symlinked entries.
mkdir -p nested .hidden
printf '# Planning\n- [ ] Draft proposal #alpha\n' >nested/project.md
printf '# Hidden\n' >.hidden/ignored.md
ln -s nested/project.md linked.md
run index
has 'Planning'
has 'alpha'
lacks 'Hidden'
run tasks --json
has '"path":"nested/project.md"'
lacks 'linked.md'
run index --stats
has '(0 indexed)'
cp source.md copy.md
reject index --rebuild
has 'Duplicate'
rm copy.md
run index --stats
has '(0 indexed)'
run search --tag=alpha
has 'nested/project.md'

# Rebuilding from only Markdown and resolving symlinked parent directories.
rm .zk/index.sqlite
ln -s "$home/nv" "$home/link"
export ZK_VAULT="$home/link"
run index --rebuild
run search aws
has 'AWS storage'
run doctor
echo 'zk smoke tests passed'
