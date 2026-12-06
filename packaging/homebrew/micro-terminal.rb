cask "micro-terminal" do
  version "1.0.6"
  sha256 "5aeac0ec6c7c0fd5ada3d3f7d38577cf06a9803a921e9710ed664490361e4424"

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
