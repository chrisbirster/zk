#!/bin/sh
# Wait for every writer before querying. No wall-clock or scheduling assumptions.
set -eu
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-parallel.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
export HOME="$home" ZK_VAULT="$home/nv" LC_ALL=C
unset ZK_CONFIG XDG_CONFIG_HOME
cd "$home"
wait_all() {
    failed=0
    for pid in $pids; do wait "$pid" || failed=1; done
    test "$failed" = 0
}
pids=''
for i in 1 2 3 4 5 6 7 8; do
    "$zk" new --no-edit --title="parallel $i" --tags=group >"path.$i" &
    pids="$pids $!"
done
wait_all
test "$(cat path.* | sort -u | wc -l)" -eq 8
for i in 1 2 3 4 5 6 7 8; do
    path=$(cat "path.$i")
    grep -qx "title: \"parallel $i\"" "$path"
done
test "$(cat nv/*.md | grep '^id: ' | sort -u | wc -l)" -eq 8

# All of these commands can initialize or synchronize the same SQLite file.
pids=''
for i in 1 2 3 4; do
    "$zk" search parallel --tag group --json >"result.$i" &
    pids="$pids $!"
done
wait_all
test "$(wc -l < result.1)" -eq 8
for i in 2 3 4; do cmp result.1 "result.$i"; done
"$zk" index --json | grep -Fq '"updated":0'
echo 'Concurrent creation and index initialization tests passed'
