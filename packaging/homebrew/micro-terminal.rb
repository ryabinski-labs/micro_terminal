cask "micro-terminal" do
  version "1.0.4"
  sha256 "8ce4f3124ec58a03bd57916ccffb33dc8acb2ffa663c29669e72cc298113e2a5"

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
