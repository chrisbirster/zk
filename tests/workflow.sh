#!/bin/sh
# Test user-level configuration, templates, completion and a local Git vault.
set -eu
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-workflow.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
export HOME="$home" XDG_CONFIG_HOME="$home/config" PATH="$home/bin:$PATH"
unset ZK_CONFIG ZK_VAULT EDITOR VISUAL
mkdir "$HOME/bin"
ln -s "$zk" "$HOME/bin/zk"
cd "$home"
reject() {
    if "$zk" "$@" > log 2>&1; then
        echo "Unexpected success: zk $*" >&2
        exit 1
    fi
}

test "$(zk --version)" = "zk 0.1.0"
zk completion bash > complete.bash
bash -n complete.bash
bash -c 'source ./complete.bash; COMP_WORDS=(zk bac); COMP_CWORD=1; _zk_complete; [[ " ${COMPREPLY[*]} " == *" backlinks "* && " ${COMPREPLY[*]} " == *" backup "* ]]'
zk completion zsh > _zk
zk completion fish > zk.fish
if command -v zsh >/dev/null; then zsh -n _zk; fi
if command -v fish >/dev/null; then fish -n zk.fish; fi
reject completion nosuchshell
test ! -e nv

cfg=$(zk config --init)
test "$cfg" = "$XDG_CONFIG_HOME/zk/config.json"
reject config --init
zk config | grep -Fq "$home/nv"
printf '%s\n' '{"vault":"~/my vault","editor":"cat","default_type":"permanent"}' > "$cfg"
created=$(zk new --no-edit)
grep -q '^type: permanent$' "$created"
grep -q '^## Claim' "$created"
test -f "$home/my vault/$(basename "$created")"
id=$(sed -n 's/^id: "\(.*\)"$/\1/p' "$created")
zk open "$id" | cmp - "$created"
for type in daily literature structure fleeting permanent; do
    path=$(zk new --type="$type" --no-edit --title="sample $type")
    grep -q "^type: $type$" "$path"
    grep -q '^## ' "$path"
    zk search --type "$type" | grep -Fq "sample $type"
done
reject new --type=unknown
test "$(zk search --type=permanent | wc -l | tr -d ' ')" = 2
printf '\n[[not-found]]\n' >> "$created"
zk doctor 2>&1 | grep -Fq '1 broken link'
zk broken | grep -Fq 'not-found'
export ZK_CONFIG="$home/override.json" ZK_VAULT="$home/git vault"
reject config
printf '%s\n' '{"vault":"/unselected"}' > "$ZK_CONFIG"
zk doctor --fix
test -f "$ZK_VAULT/.zk/index.sqlite"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_AUTHOR_NAME='zk test' GIT_AUTHOR_EMAIL='tests@example.invalid'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git init -q
export GIT_TEMPLATE_DIR="$home/empty"
mkdir "$GIT_TEMPLATE_DIR"
reject git status
zk git init
zk git init
cd "$ZK_VAULT"
mkdir nested nested/.hidden
printf 'A\n' > 'nested/a file.MD'
printf 'B\n' > b.md
printf 'hidden\n' > nested/.hidden/test.md
printf 'hidden\n' > .dot.md
printf 'attachment\n' > attachment.txt
git add attachment.txt
zk git status | grep -q 'b.md'
zk git commit -m 'First snapshot'
test "$(git ls-tree -r --name-only HEAD)" = "$(printf 'b.md\nnested/a file.MD')"
test "$(git diff --cached --name-only)" = attachment.txt
zk git log | grep -q 'First snapshot'
test -z "$(git remote)"
rm b.md
zk git commit
test "$(git ls-tree -r --name-only HEAD)" = 'nested/a file.MD'
reject git push
reject git status -m 'unused'
echo 'Templates, configuration, completion and Git tests passed'
