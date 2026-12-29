# Releasing zk

1. Update the version in `build.zig.zon`, `src/root.zig`, `tests/workflow.sh`
   and the archive example in `README.md`. Run `zig build test` with Zig 0.17.1.
2. Once the changes land on `main`, run **Release** under GitHub Actions.
   Choose `main` and enter the numeric version without the `v`. The workflow
   checks formatting, tests the native CLI and the example host, and runs
   integration tests against optimized Linux x86-64 and native macOS binaries.
   Choose the Intel or Apple Silicon runner to test the corresponding Mac
   architecture. Both jobs cross-compile the other architecture. The publication job
   verifies that all four packages contain `bin/zk` and that `main` has not
   advanced. It creates a release with four archives and a checksum file.
   Leave existing tags and release files intact.
3. After publication, refresh the formula from the published checksums.
   Work from a clean checkout of the tested commit. Review the diff before
   committing it. The tap points to the latest tested release, so the formula
   update follows the release commit.

```sh
set -eu
version=$(awk -F'"' '/[.]version =/ {print $2; exit}' build.zig.zon)
dir=$(mktemp -d)
gh release download "v$version" --dir "$dir" --pattern SHA256SUMS
python3 scripts/formula.py "$version" < "$dir/SHA256SUMS" > "$dir/zk.rb"
cp "$dir/zk.rb" Formula/zk.rb
git diff -- Formula/zk.rb
```

The macOS CI job taps the checkout, installs the pinned package and tests
creation and search in a temporary vault.
