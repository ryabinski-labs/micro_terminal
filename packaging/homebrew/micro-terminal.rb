cask "micro-terminal" do
  version "1.0.8"
  sha256 "e0a952bf15a1f0425de9cd0b32053b1f7eb75e09159e52195f4b9925a8b772df"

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
