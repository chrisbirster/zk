#!/bin/sh
# Complete a real note workflow, lose the cache and recover it from two formats.
set -eu
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-recovery.XXXXXXXX")
home=$(cd "$home" && pwd -P)
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
cd "$home"
unset ZK_CONFIG XDG_CONFIG_HOME
export HOME="$home" ZK_VAULT="$home/nv"
mkdir -p nv/books nv/images
book='books/Reading Notes.MD'
printf '%s\r\n' '---' 'id: book' 'type: literature' 'title: Field guide' 'tags: [botany]' '---' \
    '## Flowers' 'Peonies #plants' '- [x] Read' > "nv/$book"
printf '%s\n' '---' 'id: plan' 'title: Garden' '---' '- [ ] Plant' > nv/plan.md
printf 'No frontmatter and no final newline' > nv/other.md
"$zk" link plan book
"$zk" link book other.md
asset='images/line
break.bin'
printf 'abc' > "nv/$asset"
: > nv/images/empty.bin

# Compare the complete query results after each recovery, including task line
# numbers and the ID of the file that lacks frontmatter.
query() {
    result=$("$zk" "$@" --json)
    printf '%s\n' "$result"
}
queries() {
    query graph
    query backlinks book
    query links book
    query tasks
    query tags
    query search peonies --type=literature --tag=plants
    query stats
}
queries > baseline
grep -Fq '"source":"book","target":"other.md"' baseline
grep -Fq '"source":"plan","target":"book"' baseline
grep -Fq '"open":1' baseline
grep -Fq '"done":1' baseline
grep -Fq '"tag":"botany"' baseline
"$zk" search peonies --type=literature --tag=plants | grep -Fq "$book"

rm nv/.zk/index.sqlite
"$zk" backup nv-backup
"$zk" backup nv-backup-2
"$zk" export nv-export
test ! -e nv/.zk/index.sqlite
cmp nv-backup/.zk-backup.sha256 nv-backup-2/.zk-backup.sha256
test ! -e nv-export/images

# A same-size change must fail verification before any files are published.
export ZK_VAULT="$home/recovered"
printf 'xyz' > "nv-backup/$asset"
if "$zk" restore nv-backup > errors 2>&1; then
    echo 'A corrupted attachment passed restore verification' >&2
    exit 1
fi
grep -Fq 'Backup verification failed' errors
test -z "$(ls -A recovered)"
cp "nv/$asset" "nv-backup/$asset"

# Restore over an empty vault with a stale index from a different notebook.
printf 'Obsolete\n' > recovered/gone.md
"$zk" search obsolete | grep -Fq gone.md
rm recovered/gone.md
"$zk" restore nv-backup
cmp "nv/$asset" "recovered/$asset"
cmp nv/images/empty.bin recovered/images/empty.bin
queries > after-restore
cmp baseline after-restore
rm recovered/.zk/index.sqlite
"$zk" index --rebuild >/dev/null
queries > after-rebuild
cmp baseline after-rebuild

# An imported fallback ID can collide with an explicit ID under another name.
export ZK_VAULT="$home/imported"
mkdir imported
printf '%s\n' '---' 'id: other.md' '---' 'Do not overwrite' > imported/keeper.md
if "$zk" import nv-export > errors 2>&1; then
    echo 'A duplicate fallback ID was imported' >&2
    exit 1
fi
grep -Fq 'Duplicate ID other.md' errors
test "$(ls -A imported)" = keeper.md
mv imported/keeper.md keeper.md
"$zk" import nv-export
queries > after-import
cmp baseline after-import
for file in "$book" plan.md other.md; do
    cmp "nv/$file" "recovered/$file"
    cmp "nv/$file" "imported/$file"
done
echo 'Vault and index recovery tests passed'
