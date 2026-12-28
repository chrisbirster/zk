# zk

A local Markdown Zettelkasten for macOS and Linux. Create a note in your editor,
find it by text or tag, follow backlinks, and collect tasks across the vault.
Built with [Thrawn](https://github.com/chrisbirster/thrawn) and Zig 0.17.1.

Your notes live in **`~/nv`**. The SQLite FTS5 index in `~/nv/.zk/index.sqlite`
is disposable. The commands run locally and need no server, account or API key.

## Try it

Install [Zig 0.17.1](https://ziglang.org/download/#release-0.17.1). The first build
fetches pinned Thrawn and SQLite sources. SQLite compiles into the executable.

```sh
git clone https://github.com/chrisbirster/zk.git
cd zk
zig build test
zig build -Doptimize=small
./zig-out/bin/zk --help
```

Check `type -a zk` before installing. Other tools also use this name. The
following skips installation if that destination already exists.

```sh
mkdir -p "$HOME/.local/bin"
if [ ! -e "$HOME/.local/bin/zk" ] && [ ! -L "$HOME/.local/bin/zk" ]; then
  install -m 755 zig-out/bin/zk "$HOME/.local/bin/zk"
fi
export PATH="$HOME/.local/bin:$PATH"
```

Once `command -v zk` points to your installation, initialize the vault.

```sh
zk doctor --fix
zk doctor
zk new --title="AWS storage" --tags="aws, cloud"
zk search aws
```

To try a separate vault, set `export ZK_VAULT="$HOME/notes-test"` before
running the commands. Use an absolute path. Keep the vault outside this source
repository so your notes stay private. Back up the Markdown files, and exclude
`.zk/` from sync and version control. The index contains a copy of the text.

## Commands

| Command | Behavior |
| --- | --- |
| `zk doctor` | Inspect the host, PATH, vault permissions, and index health without creating files. Installation warnings allow running from a checkout. |
| `zk doctor --fix` | Create missing directories and initialize or refresh the index. Leaves your shell configuration alone. |
| `zk new` | Write a note, print its path, and open it on an interactive terminal using VISUAL, EDITOR, or vi. Pass `--no-edit` to skip the editor. |
| `zk search` | List notes, or combine text, dates, tags, and ID filters. Shows title, ID, relative path and date. |
| `zk index` | Refresh the index and list tags and subjects with counts. Use `--stats` for totals or `--rebuild` to reparse every note. |
| `zk tasks` | List checkboxes with file paths and line numbers. Use `--open` or `--done` to filter. |

Use `--help` after a command to see its options. Search, tasks and index
support `--json` for JSON Lines output. Index emits a single summary object.

### Search

```sh
zk search aws
zk search --month october --keys="one, two, three"
zk search --year=2026 --tag="one, two" --key=apple
zk search --id="5af332eq3234sdr44" --backlinks
zk search "object storage" --tag=aws --json
zk tasks --open
```

Each keyword or quoted phrase must match the title or body. Each tag must
match a whole tag, case-insensitive for ASCII. Repeat `--tag` or use commas.
Dates come from the note's `date` field. A month alone spans all years.
Use the full month name, three-letter abbreviation, or number from 1 to 12.
With `--backlinks`, the results are the notes that point to the requested ID.

### Notes and links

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

### Index behavior

Search and tasks scan the vault automatically. Each scan reads regular UTF-8
Markdown files under 64 MiB, skipping hidden paths and symlinked entries.
Only changed files are reparsed. Deletions, moves and edits are applied in a
transaction. Duplicate IDs abort the update and identify the conflicting files.
A missing index is recreated from the notes. The scan still reads every note,
so its cost grows with total vault size.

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

The [package manifest](build.zig.zon) pins a
[Thrawn build compatibility commit](https://github.com/chrisbirster/thrawn/commit/2bf2d96f2269535295b42a75975a1ae10dd2509d)
and the SQLite 3.54.1 amalgamation. Both are checked by content hash.
`zig build test` runs unit tests and isolated shell tests of the standalone CLI,
the nested host command and the symlink entry point. The tests use temporary
homes and vaults.
