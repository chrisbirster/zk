#!/bin/sh
# Offline graph, catalogs and deterministic discovery in an isolated vault.
set -eu
unset ZK_CONFIG XDG_CONFIG_HOME
case "$1" in /*) zk=$1 ;; *) zk=$PWD/$1 ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/zk-discovery.XXXXXXXX")
trap 'rm -rf "$home"' 0
trap 'exit 1' HUP INT TERM
unset XDG_CONFIG_HOME ZK_CONFIG
export HOME="$home" ZK_VAULT="$home/nv"
mkdir "$ZK_VAULT"

run() { out=$("$zk" "$@"); }
fail() { printf '%s\n%s\n' "$1" "${out:-}" >&2; exit 1; }
has() { case "$out" in *"$1"*) ;; *) fail "Missing $1" ;; esac; }
lacks() { case "$out" in *"$1"*) fail "Unexpected $1" ;; esac; }
reject() { if out=$("$zk" "$@" 2>&1); then fail "Unexpected success: $*"; fi; }

run graph --json
test "$out" = '{"nodes":[],"edges":[]}'
run review
test -z "$out"
run stats --json
has '"notes":0'

cat >"$ZK_VAULT/seed.md" <<'EOF'
---
id: seed
title: 'Cloud "costs" \ path'
tags: [AWS, aws]
date: 2020-02-01
---
## Storage
Durability elasticity
[[linked]] [[missing]]
- [ ] Estimate
- [x] Compare
EOF
cat >"$ZK_VAULT/neighbor.md" <<'EOF'
---
id: neighbor
title: Replication
tags: [aws,backup]
date: 2021-02-03
---
## Storage
Durability
EOF
cat >"$ZK_VAULT/linked.md" <<'EOF'
---
id: linked
title: Existing reference
date: 2022-01-01
---
[[seed]]
EOF
cat >"$ZK_VAULT/word.md" <<'EOF'
---
id: word
title: Elasticity
date: 2023-10-12
---
EOF
cat >"$ZK_VAULT/future.md" <<'EOF'
---
id: future
title: Parsley
date: 2999-02-01
---
EOF

run stats --json
has '"notes":5'
has '"tags":2'
has '"subjects":1'
has '"links":3'
has '"broken":1'
has '"orphans":3'
has '"tasks":2'
has '"open":1'
has '"done":1'
run tags --json
has '"tag":"AWS","count":2'
has '"tag":"backup","count":1'
run subjects --json
has '"subject":"Storage","count":2'
run graph --json
has '"id":"future"'
has '"id":"missing","title":"missing","path":"","missing":true'
has '"source":"seed","target":"linked"'
run graph
has 'digraph zk {'
has '"seed" -> "missing"'
has 'label="Cloud \"costs\" \\ path"'
has 'style=dashed'
if command -v dot >/dev/null; then
    printf '%s\n' "$out" | dot -Tsvg >/dev/null
fi

run recent --limit=1 --json
has '"id":"future"'
lacks '"id":"word"'
run review --limit 20 --json
has '"id":"word"'
lacks '"id":"future"'
run review --limit=2
test "$(printf '%s\n' "$out" | wc -l)" -eq 2
test "$out" = "$("$zk" review --limit=2)"

run related seed --limit 1 --json
has '"id":"linked"'
has '"reasons":"incoming,outgoing"'
lacks '"id":"neighbor"'
run related seed --json
has '"id":"neighbor"'
has '"reasons":"subject,tag,text"'
has '"id":"word"'
lacks '"id":"seed"'
lacks '"id":"future"'
run suggest seed --json
has '"kind":"link","id":"neighbor"'
has '"kind":"tag","tag":"backup"'
lacks '"id":"linked"'
lacks '"tag":"missing"'
lacks '"tag":"linked"'
lacks '"tag":"aws"'
lacks '"tag":"AWS"'
run suggest seed --limit 2
test "$(printf '%s\n' "$out" | wc -l)" -eq 2
run suggest word --json
has '"tag":"elasticity"'
reject related nonexistent
reject suggest nonexistent
reject recent --limit=0
reject review --limit=x
reject suggest seed --limit=99999999999999999
reject related seed --limit=-1

# Empty templates are not evidence of a relationship.
for id in a b; do
    cat >"$ZK_VAULT/$id.md" <<EOF
---
id: $id
title: $id
type: daily
---
## Priorities

## Journal

## Reflection
EOF
done
run related a
test -z "$out"
run suggest a
test -z "$out"
echo 'Discovery tests passed'
