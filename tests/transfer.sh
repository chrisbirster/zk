#!/bin/sh
# Transfers are independent of the SQLite cache and never overwrite existing data.
set -eu
unset ZK_CONFIG XDG_CONFIG_HOME
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-transfer.XXXXXXXX")
home=$(cd "$home" && pwd -P)
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
cd "$home"
unset XDG_CONFIG_HOME ZK_CONFIG
export HOME="$home" ZK_VAULT="$home/nv"
reject() {
    if "$zk" "$@" > "$home/errors" 2>&1; then
        echo "Unexpected success: zk $*" >&2
        exit 1
    fi
}
mkdir -p nv/folder nv/.zk nv/.git outside
printf '%s\n' '---' 'id: stable' '---' 'Linked note' > 'nv/folder/one world.MD'
printf 'See [[stable]]\n' > nv/two.md
printf '\000\012binary\377' > nv/folder/image.png
printf 'Bad cache' > nv/.zk/index.sqlite
printf 'Private' > nv/.git/config
printf 'Hidden' > nv/folder/.hidden.md
printf 'Never copy' > outside/secret.md
ln -s "$home/outside" nv/symlink
ln -s "$home/outside/secret.md" nv/leak.md

reject backup nv
reject backup nv/sub/backup
test ! -e nv/sub
reject export .
reject import .
reject export nv/symlink/export
test ! -e outside/export
ln -s "$home/outside" linked
reject import linked
reject backup linked/new
test ! -e outside/new
"$zk" export notes
cmp 'notes/folder/one world.MD' 'nv/folder/one world.MD'
cmp notes/two.md nv/two.md
for path in .zk .git .zk-backup.sha256 folder/image.png folder/.hidden.md symlink leak.md; do
    test ! -e "notes/$path"
done
reject export notes

"$zk" backup 'copies/first backup'
snap='copies/first backup'
reject backup "$snap"
cmp "$snap/folder/image.png" nv/folder/image.png
for path in .zk .git folder/.hidden.md symlink leak.md; do test ! -e "$snap/$path"; done
test -s "$snap/.zk-backup.sha256"
reject restore "$snap"
cmp 'nv/folder/one world.MD' 'notes/folder/one world.MD'

export ZK_VAULT="$home/restored"
reject restore notes
mkdir -p restored/.zk
printf 'Preserve metadata' > restored/.zk/local
printf 'Changed' >> "$snap/folder/image.png"
reject restore "$snap"
test ! -e restored/two.md
cp nv/folder/image.png "$snap/folder/image.png"
mv "$snap/two.md" "$snap/renamed.md"
reject restore "$snap"
mv "$snap/renamed.md" "$snap/two.md"
printf 'Extra' > "$snap/extra"
reject restore "$snap"
rm "$snap/extra"
mv "$snap/.zk-backup.sha256" original
ln -s "$home/original" "$snap/.zk-backup.sha256"
reject restore "$snap"
rm "$snap/.zk-backup.sha256"
mv original "$snap/.zk-backup.sha256"
test ! -e restored/folder
"$zk" restore "$snap"
test "$(cat restored/.zk/local)" = 'Preserve metadata'
cmp restored/folder/image.png nv/folder/image.png
cmp restored/two.md nv/two.md
test ! -e restored/.zk-backup.sha256
"$zk" search --id=stable --backlinks | grep -q 'two.md'

mkdir incoming
printf 'Must not be published\n' > incoming/a.md
cp 'nv/folder/one world.MD' incoming/clone.md
reject import incoming
test ! -e restored/a.md
rm incoming/clone.md
printf '%s\n' '---' 'id: repeated' '---' > incoming/b.md
cp incoming/b.md incoming/c.md
reject import incoming
test ! -e restored/a.md
rm incoming/b.md incoming/c.md
printf '\377' > incoming/bad.md
reject import incoming
test ! -e restored/a.md
rm incoming/bad.md
printf 'Do not overwrite\n' > incoming/two.md
reject import incoming
test ! -e restored/a.md
cmp restored/two.md nv/two.md
rm incoming/two.md
mkdir incoming/redirect
printf 'No escape' > incoming/redirect/note.md
ln -s "$home/outside" restored/redirect
reject import incoming
test ! -e outside/note.md
test ! -e restored/a.md

export ZK_VAULT="$home/new vault"
"$zk" import notes
cmp 'new vault/folder/one world.MD' 'nv/folder/one world.MD'
"$zk" search --id=stable --backlinks | grep -q 'two.md'
echo 'Import, export, backup and restore tests passed'
