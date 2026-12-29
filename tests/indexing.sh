#!/bin/sh
# Assert the difference between a live, read-only inspection and a sync.
set -eu
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-index.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
export HOME="$home" ZK_VAULT="$home/nv"
unset XDG_CONFIG_HOME ZK_CONFIG
cd "$home"
reject() {
    if "$zk" "$@" >log 2>&1; then
        echo "Unexpected success of zk $*" >&2
        exit 1
    fi
}
mkdir nv
printf '%s\n' '---' 'id: stable' '---' 'first' >nv/topic.md
touch -t 202501021215 nv/topic.md
"$zk" index --json | grep -Fq '"updated":1'
db=nv/.zk/index.sqlite
cp "$db" before.db

# Equal size and mtime. Inspecting the new content must not consume the edit.
printf '%s\n' '---' 'id: stable' '---' 'other' >nv/topic.md
touch -t 202501021215 nv/topic.md
printf 'See [[missing]]\n' >nv/link.md
"$zk" doctor >ready 2>warnings
grep -Fq '2 notes' ready
grep -Fq '1 broken link' warnings
cmp before.db "$db"
"$zk" index --json | grep -Fq '"updated":2'
old=$("$zk" search first)
test -z "$old"
"$zk" search other | grep -Fq stable
"$zk" index --json | grep -Fq '"updated":0'

# A failed rebuild must leave the previous on-disk transaction intact.
cp "$db" committed.db
printf 'non-UTF8\377\n' >nv/bad.md
reject index --rebuild
grep -q 'bad.md' log
cmp committed.db "$db"
rm nv/bad.md
"$zk" index --json | grep -Fq '"updated":0'

# Refuse to use either a cache symlink or a linked database, even for repair.
mv nv/.zk cache
ln -s "$home/cache" nv/.zk
reject doctor --fix
reject index --rebuild
rm nv/.zk
mkdir nv/.zk
ln -s "$home/cache/index.sqlite" "$db"
reject doctor
reject doctor --fix
reject search
cmp committed.db cache/index.sqlite
rm "$db"
printf 'unrecognized database\n' >"$db"
cp "$db" original
reject index --rebuild
cmp original "$db"
rm "$db"
"$zk" doctor --fix >/dev/null 2>warnings
"$zk" search other | grep -Fq stable
echo 'Index integrity and live inspection tests passed'
