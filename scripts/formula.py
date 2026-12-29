"""Render the tap formula from the published SHA256SUMS on stdin."""
import re
import sys

version = sys.argv[1]
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    sys.exit("Expected a numeric release version")
sums = {}
for line in sys.stdin:
    checksum, filename = line.split()
    if not re.fullmatch("[0-9a-f]{64}", checksum) or filename in sums:
        sys.exit("Invalid checksum list")
    sums[filename] = checksum
if len(sums) != 4:
    sys.exit("Expected four packages")

print(f'''class Zk < Formula
  desc "Local Markdown Zettelkasten with backlinks, discovery and full-text search"
  homepage "https://github.com/chrisbirster/zk"
  version "{version}"''')
for platform, target in [("macos", "macos"), ("linux", "linux-musl")]:
    print(f"\n  on_{platform} do")
    print("    if Hardware::CPU.arm?")
    for arch in ["aarch64", "x86_64"]:
        if arch == "x86_64":
            print("    else")
        name = f"zk-{version}-{arch}-{target}.tar.gz"
        print(f'      url "https://github.com/chrisbirster/zk/releases/download/v{version}/{name}"')
        print(f'      sha256 "{sums[name]}"')
    print("    end\n  end")
print('''
  def install
    bin.install "bin/zk"
    bash_completion.install "completions/zk.bash" => "zk"
    zsh_completion.install "completions/_zk"
    fish_completion.install "completions/zk.fish"
    prefix.install "THRAWN-LICENSE"
  end

  test do
    ENV["ZK_VAULT"] = (testpath/"vault").to_s
    system bin/"zk", "doctor", "--fix"
    system bin/"zk", "new", "--no-edit", "--type=permanent", "--title=First idea"
    assert_match "First idea", shell_output("#{bin}/zk search --type=permanent")
  end
end''')
