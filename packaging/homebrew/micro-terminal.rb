cask "micro-terminal" do
  version "1.0.5"
  sha256 "7de519af7c120d8992011f689bb31d26ea9bb3cc86252f30bc3ae2a6a5fef399"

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
