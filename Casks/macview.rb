cask "macview" do
  version "1.4.1"
  sha256 "fead97d64fdcd1104a5f0c0b75a9baef32a37b26f2e311b43acfd4bad6a9dd3c"

  url "https://github.com/midom/MacView/releases/download/v#{version}/MacView-#{version}-arm64.dmg"
  name "MacView"
  desc "Native macOS Activity Monitor and Apple Silicon hardware counter telemetry app"
  homepage "https://github.com/midom/MacView"

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "MacView.app"
end
