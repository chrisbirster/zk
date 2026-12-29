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
echo 'Thrawn host and symlink tests passed'
