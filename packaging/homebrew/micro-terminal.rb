cask "micro-terminal" do
  version "1.0.5"
  sha256 "cc8e90c9ecc951d835a4d4ce27610e0e4f2ff03fd1be0956a4a9a7575b571c40"

  url "https://github.com/ryabinski-labs/micro_terminal/releases/download/v#{version}/micro_terminal.dmg"
  name "micro_terminal"
  desc "Memory-lean macOS terminal with compressed scrollback"
  homepage "https://github.com/ryabinski-labs/micro_terminal"

  livecheck do
    url :url
    strategy :github_latest
  end

  app "micro_terminal.app"

  zap trash: "~/.config/micro_terminal"
end
