#!/bin/sh
# Public CLI contracts, redirected streams, configuration and editor execution.
set -eu
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-cli.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
cd "$home"
export HOME="$home"
unset XDG_CONFIG_HOME ZK_CONFIG ZK_VAULT VISUAL EDITOR
reject() {
    if "$zk" "$@" >output 2>errors; then
        echo "Unexpected success of zk $*" >&2
        exit 1
    fi
    test -s errors
}

# Help and completion should be available even with a broken configuration.
export ZK_CONFIG="$home/config.json"
printf 'invalid json\n' >config.json
"$zk" --help | grep -q 'backlinks'
"$zk" new --help | grep -q -- '--type'
"$zk" --thrawn-complete 'lin' | grep -qx 'link'
reject new --no-edit
reject doctor --fix
test ! -e nv
for settings in '{"vault":"relative"}' '{"default_type":"invalid"}' '{"vault":"~/a","vault":"~/b"}'; do
    printf '%s\n' "$settings" >config.json
    reject doctor --fix
done
test ! -e relative
test ! -e a
test ! -e b
printf '%s\n' '{"vault":"~/folder with spaces","editor":"cat"}' >config.json

# Bad arguments must not execute any handler.
reject new unexpected
reject link only-one
reject show
reject tasks --done --open
reject doctor --unknown
reject search --backlinks
test ! -d "folder with spaces"

# Several processes may share the same file descriptor, as in a shell script.
version=$("$zk" --version)
( "$zk" version; "$zk" version ) >versions
printf '%s\n%s\n' "$version" "$version" >expected
cmp expected versions
( "$zk" no-such-command-one || :; "$zk" no-such-command-two || : ) 2>both
grep -q no-such-command-one both
grep -q no-such-command-two both

# The vault setting and note path must be passed as data, never shell code.
export ZK_VAULT="$home/other vault"
mkdir "$ZK_VAULT"
file="$ZK_VAULT/"'literal $(touch INJECTED).md'
printf '%s\n' '---' 'id: sample' 'title: "Tabs\tand quotes \"α\""' '---' 'Text' >"$file"
"$zk" search --json >rows
test "$(wc -l <rows)" -eq 1
grep -Fq '"title":"Tabs\tand quotes \"α\""' rows
"$zk" open sample >opened
cmp opened "$file"
cat >editor <<'SH'
set -eu
test "$#" = 2
printf '%s\n%s\n' "$1" "$2"
SH
export VISUAL='sh editor visual' EDITOR='sh editor fallback'
printf 'visual\n%s\n' "$file" >expected
"$zk" open sample >opened
cmp expected opened
printf 'fallback\n%s\n' "$file" >expected
VISUAL=' ' "$zk" open sample >opened
cmp expected opened
test ! -e INJECTED
test ! -e "folder with spaces"
export VISUAL=false
reject open sample
grep -q EditorFailed errors
"$zk" new --title=Detached </dev/null >path
test -f "$(cat path)"
echo 'CLI routing, streams, configuration and editor tests passed'
