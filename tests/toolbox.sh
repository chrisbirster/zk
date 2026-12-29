#!/bin/sh
# Exercise the imported tree, its adapter and dispatch by executable name.
set -eu
unset ZK_CONFIG XDG_CONFIG_HOME
case "$1" in /*) cb=$1 ;; *) cb=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-host.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
export HOME="$home" PATH="$home/.local/bin:$PATH"
unset ZK_VAULT
cd "$home"
mkdir -p "$HOME/.local/bin"
ln -s "$cb" "$HOME/.local/bin/zk"
"$cb" zk doctor --fix >/dev/null
"$cb" zk new --no-edit --title="Host test" >/dev/null
test -f "$HOME/nv/.zk/index.sqlite"
direct=$(zk search host --json)
nested=$("$cb" zk search host --json)
test "$direct" = "$nested"
printf '%s\n' "$nested" | grep -q '"title":"Host test"'
"$cb" zk search --help | grep -q 'cb zk search'
zk search --help | grep -q '^zk search'
test "$(zk --thrawn-complete sea)" = 'search'
test "$("$cb" --thrawn-complete zk sea)" = 'search'
# Reuse the host with commands that read and update relationships.
id=$(zk search host | cut -f2)
printf '%s\n' '---' 'id: target' 'title: Other' '---' >"$HOME/nv/target.md"
"$cb" zk link "$id" target >/dev/null
zk backlinks target --json >incoming
test -s incoming
"$cb" zk backlinks target --json >nested
cmp incoming nested
(zk show target; "$cb" zk show target) >two
cat "$HOME/nv/target.md" "$HOME/nv/target.md" >expected
cmp expected two
echo 'Thrawn host and symlink tests passed'
