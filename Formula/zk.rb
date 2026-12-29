class Zk < Formula
  desc "Local Markdown Zettelkasten with backlinks, discovery and full-text search"
  homepage "https://github.com/chrisbirster/zk"
  version "0.1.0"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/chrisbirster/zk/releases/download/v0.1.0/zk-0.1.0-aarch64-macos.tar.gz"
      sha256 "ca8952e2f99a3e3a4f191ac5690f7d8ca5bb9e2c58d9490d237b30ae1bf40dd2"
    else
      url "https://github.com/chrisbirster/zk/releases/download/v0.1.0/zk-0.1.0-x86_64-macos.tar.gz"
      sha256 "ae5fe16711fff08ea095f46af8819611b299327c9ea42bea9193aa79cfbd3867"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/chrisbirster/zk/releases/download/v0.1.0/zk-0.1.0-aarch64-linux-musl.tar.gz"
      sha256 "6f73758d60ff6e0f0c157b73e6093bf0fbc0db7eeffbf8f9566ea489d1855cf8"
    else
      url "https://github.com/chrisbirster/zk/releases/download/v0.1.0/zk-0.1.0-x86_64-linux-musl.tar.gz"
      sha256 "5f2a83e22fb366d00380e45d80eb4bb09b2dc99735d96cc380b6cf0dd8c9c5fd"
    end
  end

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
end
