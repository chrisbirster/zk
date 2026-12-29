#!/bin/sh
# Exercise ID resolution and ensure links persist in plain Markdown.
set -eu
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-nav.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
export HOME="$home" ZK_VAULT="$home/my vault"
unset ZK_CONFIG XDG_CONFIG_HOME
mkdir -p "$ZK_VAULT/sub folder"
cd "$ZK_VAULT"
reject() {
    if "$zk" "$@" >"$home/failure" 2>&1; then
        echo "Unexpected success of zk $*" >&2
        exit 1
    fi
}

test -z "$("$zk" random)"
src='sub folder/source.md'
cat >"$src" <<'MD'
---
id: a
title: Source
---
Fenced sample
~~~
[[b]]
~~~
MD
printf 'Text without a final newline' >>"$src"
printf '%s\n' '---' 'id: b' 'title: Destination' '---' >dest.md
printf '[[missing]]\n[[alone.md]]\n' >alone.md
printf '~~~\n' >unclosed.md
cp "$src" "$home/expected"
"$zk" show a >"$home/actual"
cmp "$home/expected" "$home/actual"
test -z "$("$zk" links a)"
test -z "$("$zk" backlinks b)"
reject show nonexistent
reject open ../../something
reject link a nonexistent
reject link a a
reject link unclosed.md b
test "$(cat unclosed.md)" = '~~~'
cmp "$home/expected" "$src"
printf 'Private\n' >"$home/private.md"
ln -s "$home/private.md" hidden.md
reject show hidden.md
reject link hidden.md b
test "$(cat "$home/private.md")" = 'Private'

# A hard link could be shared with a file outside the vault.
ln "$src" "$home/external.md"
reject link a b
cmp "$home/external.md" "$home/expected"
rm "$home/external.md"
"$zk" link a b
printf '\n[[b|Destination]]\n' >>"$home/expected"
cmp "$home/expected" "$src"
"$zk" link a b
cmp "$home/expected" "$src"
mv dest.md renamed.md
"$zk" links a --json | grep -q '"path":"renamed.md"'
test "$("$zk" backlinks b --json)" = "$("$zk" search --id=b --backlinks --json)"
"$zk" backlinks b | grep -q 'Source'
"$zk" broken --json | grep -Fq '"target":"missing"'
"$zk" links alone.md | grep -Fq '[missing]'
orphans=$("$zk" orphans --json)
printf '%s\n' "$orphans" | grep -Fq '"id":"alone.md"'
test "$(printf '%s\n' "$orphans" | wc -l)" -eq 2
"$zk" random --json | grep -q '"id":'
cat >"$home/editor" <<'SH'
test "$#" -eq 1 || exit 1
printf '%s' "$1"
SH
VISUAL="sh '$home/editor'" "$zk" open a >"$home/opened"
test "$(cat "$home/opened")" = "$ZK_VAULT/$src"
rm renamed.md
"$zk" broken | grep -Fq "$src"
"$zk" backlinks b | grep -Fq 'Source'
"$zk" orphans | grep -Fq 'Source'
test "$("$zk" broken | wc -l)" -eq 2
echo 'Navigation and link safety tests passed'
