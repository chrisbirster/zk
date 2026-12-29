# zk

A Markdown Zettelkasten for macOS and Linux. Capture one idea, link it to
another and find it later by text, tag, date or connection. The CLI runs
locally with no account or network service. It uses [Thrawn](https://github.com/chrisbirster/thrawn)
and Zig 0.17.1.

Your notes live in **`~/nv`**. The SQLite FTS5 index at `~/nv/.zk/index.sqlite`
can be regenerated from the notes. Keep the vault outside this source tree.
The index contains a copy of your text. Exclude `.zk/` from sync and backups.

## Install

Check `type -a zk` first. Several tools use this executable name. Choose one
installation method and check `zk --version` before using a real vault.

### Homebrew

Use the fully qualified name to select this project. The tap installs a
prebuilt binary plus Bash, Zsh and Fish completions.

```sh
brew tap chrisbirster/zk https://github.com/chrisbirster/zk
brew install chrisbirster/zk/zk
zk --version
zk doctor --fix
```

### Release archive

Get an archive and `SHA256SUMS` from [GitHub Releases](https://github.com/chrisbirster/zk/releases).
Choose `aarch64` for Apple Silicon or ARM64 Linux and `x86_64` for Intel Macs
or x86-64 Linux. Linux binaries are statically linked with musl. SQLite is built in.
Run these commands from your download directory, changing the archive name
to the one you downloaded. Stop if checksum verification fails.

```sh
archive=zk-0.1.0-aarch64-macos.tar.gz
awk -v f="$archive" '$2 == f' SHA256SUMS | shasum -a 256 -c - &&
  tar -xzf "$archive" &&
  mkdir -p "$HOME/.local/bin" &&
  test ! -e "$HOME/.local/bin/zk" && test ! -L "$HOME/.local/bin/zk" &&
  install -m 755 "${archive%.tar.gz}/bin/zk" "$HOME/.local/bin/zk"
export PATH="$HOME/.local/bin:$PATH"
```

### Build from source

Install [Zig 0.17.1](https://ziglang.org/download/#release-0.17.1).
The first build downloads the dependencies pinned in [build.zig.zon](build.zig.zon).
The integration tests also need Git and Bash.

```sh
git clone https://github.com/chrisbirster/zk.git
cd zk
zig build test
zig build -Doptimize=small
mkdir -p "$HOME/.local/bin"
if [ ! -e "$HOME/.local/bin/zk" ] && [ ! -L "$HOME/.local/bin/zk" ]; then
  install -m 755 zig-out/bin/zk "$HOME/.local/bin/zk"
fi
export PATH="$HOME/.local/bin:$PATH"
```

## First two notes

Start in an empty vault. To experiment, set `ZK_VAULT` to a separate absolute
directory before running these commands.

```sh
zk doctor --fix
zk new --type=literature --title="S3 storage classes" --tags=aws
zk new --type=permanent --title="Cold storage trades latency for cost" --tags=aws
zk search --tag=aws
```

Both notes open in your editor when run interactively. Save and close each one.
Use `--no-edit` for scripts. Search returns title, ID, relative path and date.
Use the second column to connect the permanent note to its source.

```sh
idea=$(zk search --tag=aws --type=permanent | awk -F '\t' 'NR==1 {print $2}')
source_id=$(zk search --tag=aws --type=literature | awk -F '\t' 'NR==1 {print $2}')
zk link "$idea" "$source_id"
zk links "$idea"
zk backlinks "$source_id"
zk show "$idea"
zk suggest "$idea"
```

To keep writing, use `zk open "$idea"`.

## Capture and navigation

| Command | What it does |
| --- | --- |
| `zk doctor` | Check the installation and index, then scan Markdown for broken links without updating the vault. |
| `zk doctor --fix` | Create missing directories and rebuild the index from Markdown. Warnings about PATH and broken links are informational. |
| `zk new` | Create a private timestamped Markdown file with a random permanent ID. Accepts `--title`, `--tags`, `--type` and `--no-edit`. |
| `zk open ID` / `zk show ID` | Edit the note or print its entire Markdown file. |
| `zk link FROM TO` | Append one wiki link to the source note. Repeating the same link leaves the file unchanged. |
| `zk links ID` / `zk backlinks ID` | List outgoing or incoming links. Backlinks also work for a deleted target. |
| `zk broken` / `zk orphans` | Find absent targets or notes with no connection to another existing note. |
| `zk random` | Pick a note and print its title, ID, path and date. |

Use `zk new --type=NAME` to start with headings and a searchable `type` field.
Omitting the type gives you a blank note unless you set a default.

| Type | Starting sections |
| --- | --- |
| `fleeting` | Idea and follow-up |
| `literature` | Source, key points, interpretation and connections |
| `permanent` | Claim, reasoning, evidence and connections |
| `structure` | Overview, linked notes and open questions |
| `daily` | Priorities, journal and reflection. Each invocation makes a new note. |

## Discovery

```sh
zk stats
zk tags
zk subjects
zk recent --limit=5
zk review --limit=3
zk related "$idea"
zk suggest "$idea" --limit=5
zk graph | dot -Tsvg > vault.svg
```

- `recent` orders by the note date. `review` rotates through an oldest-first
  list in daily batches at midnight UTC. Future notes are skipped and undated
  notes are included. The rotation is deterministic and keeps no review history.
- `related` scores incoming and outgoing links, shared tags, headings,
  common references and matching terms. `suggest` recommends unlinked notes
  and new tags, using the title, up to 32,768 body characters and related notes.
  These commands only report suggestions. Add a link with `zk link` or edit tags
  with `zk open`. The four commands above with ranked or dated results default
  to ten rows.
- `graph` emits Graphviz DOT. Rendering to SVG requires Graphviz. Missing
  targets have dashed outlines. `zk graph --json` emits one object with
  `nodes` and `edges`. The graph can expose note titles and IDs.
- `stats` reports note, tag, subject, link, broken link, orphan and task counts.
  `tags` and `subjects` list the number of notes per tag and heading.
- List commands accept `--json` for JSON Lines. Graph, index and stats each
  return one JSON object. Use `zk COMMAND --help` to see available options.

## Search, index and tasks

```sh
zk search aws
zk search --month october --keys="one, two, three"
zk search --year=2026 --tag="one, two" --key=apple
zk search --id="5af332eq3234sdr44" --backlinks
zk search "object storage" --type=literature --tag=aws --json
zk index
zk index --stats
zk index --rebuild
zk tasks
zk tasks --open
zk tasks --done
```

Search requires every supplied keyword, phrase and tag. Text searches cover
titles and bodies. Tags match whole values, ignoring ASCII case. Date filters
use frontmatter. A month alone spans all years and accepts a full name,
three-letter abbreviation or number. Tasks include the path and line number.
Edit the checkbox in the original note to change its status.

## Settings and shell completion

`zk config --init` creates a starter JSON file without overwriting an existing
file. `zk config` prints the effective settings. The default file is
`~/.config/zk/config.json`. It respects `XDG_CONFIG_HOME` and an explicit
absolute file path in `ZK_CONFIG`.

```json
{
  "vault": "~/nv",
  "editor": "nvim",
  "default_type": "fleeting"
}
```

`ZK_VAULT` takes precedence over the vault setting. Editor priority is
`VISUAL`, `EDITOR`, the configured editor and then `vi`. Editor arguments
such as `code --wait` are supported. Set `default_type` to `null` to disable
automatic templates.

Choose the command for your interactive shell. For Zsh, initialize completion
with `compinit` first.

```sh
source <(zk completion bash)
source <(zk completion zsh)
zk completion fish | source
```

## Local history and file transfers

```sh
zk git init
zk git status
zk git commit -m "Save reading notes"
zk git log
```

Git is optional. Configure your Git name and email before committing. These
commands operate inside the vault's own repository and never push to a remote.
Commits include visible Markdown paths, including deletions. Attachments and
unrelated staged changes stay out of the commit. Use Git only in trusted vaults.

```sh
zk backup "$HOME/vault-backup-01"
ZK_VAULT="$HOME/restored-nv" zk restore "$HOME/vault-backup-01"
ZK_VAULT="$HOME/restored-nv" zk doctor --fix
zk export "$HOME/markdown-copy"
zk import "$HOME/other-markdown"
```

- **Backup** copies visible regular files, including attachments, into a new
  or empty directory. Keep another copy on separate storage. The backup is
  unencrypted. Its SHA-256 manifest detects accidental changes.
- **Restore** verifies the manifest before publishing files. Choose a new
  vault or one with no visible entries. Existing hidden metadata is preserved.
- **Export** copies just Markdown into a new or empty directory. **Import**
  adds Markdown after checking paths, UTF-8 and duplicate IDs.
- All transfers preserve relative paths, skip hidden entries and symlinks,
  and refuse overlapping roots and overwrites. Close other writers first.
  A system interruption during final publication may leave a partial copy.
  Restore again to a fresh directory if that happens.

## Notes and links

A new note's title defaults to its UTC filename, for example
`20261228T211300.000Z.md`. The ID is generated independently of the name.
Keep that ID when you change the title or rename the file.

```markdown
---
id: "5af332eq3234sdr44"
title: "AWS storage"
date: "2026-12-28T21:13:00.000Z"
tags: ["aws", "cloud"]
---

## Storage classes
- [ ] Compare storage costs #research
- [x] Read the overview
```

From another note, write `[[5af332eq3234sdr44]]` or
`[[5af332eq3234sdr44|AWS storage]]`. Headings become subjects. Tags come
from frontmatter and inline hashtags. No generated metadata is written back
into existing notes.

The reader supports a focused subset of YAML with simple scalar fields and
inline or block tag lists. Existing notes without IDs use their relative paths,
so give them permanent IDs before renaming them. Fenced code remains searchable
but contributes no tasks, tags, headings, or links.

## Index behavior

Search and tasks scan the vault automatically. Each scan reads regular UTF-8
Markdown files under 64 MiB, skipping hidden paths and symlinked entries.
Only changed files are reparsed. Deletions, moves and edits are applied in a
transaction. Duplicate IDs abort the update and identify the conflicting files.
A missing index is recreated from the notes. The scan still reads every note,
so its cost grows with total vault size. The first sync with v0.1.0 upgrades
the earlier index and reparses type fields in a transaction. Markdown stays
unchanged.

## Embed zk in another Thrawn application

```sh
zig build toolbox -- zk search aws
zig build toolbox -- zk tasks --open
```

[The example host](examples/toolbox.zig) imports the same command tree used
by the standalone CLI. It supplies a small adapter from its own state to
`std.process.Init`. When invoked through a symlink named `zk`, the example
routes directly to that branch. This dispatch is implemented in the example
host. The standard install only installs `zk`.

The [package manifest](build.zig.zon) pins
[Thrawn v0.3.0](https://github.com/chrisbirster/thrawn/releases/tag/v0.3.0)
and the SQLite 3.54.1 amalgamation. Both are checked by content hash.

## Running the tests

Run from the repository root using Zig 0.17.1. The CLI suites require a
POSIX shell, Bash and Git. They use temporary homes and vaults. Git commits
stay in a temporary repository.

```sh
zig build test-unit --summary all
zig build test-integration --summary all
zig build test --summary all
zig build test -Doptimize=small --summary all
```

The Zig tests exercise parsing, search, recommendations, link edits and
SQLite transactions. They include a failed schema upgrade followed by a
successful retry. The integration tests run the real commands, including
concurrent note creation, rebuilding after index loss, restoring attachments,
and comparing results through the standalone and embedded CLIs.

To reproduce a single suite, build the CLI with `zig build` and run, for
example, `sh tests/recovery.sh zig-out/bin/zk`. Register new standalone
suites in [tests/standalone.txt](tests/standalone.txt). The normal test run
and the optimized release check both use this list. The toolbox suite uses
its own executable and runs separately within `test-integration`.
