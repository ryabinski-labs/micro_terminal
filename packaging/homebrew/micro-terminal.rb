cask "micro-terminal" do
  version "1.0.7"
  sha256 "254a5ebf82853148aada499b811d25a767d4042fb0ad1bc3e7244dee1681ea08"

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
