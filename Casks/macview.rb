cask "macview" do
  version "1.4.0"
  sha256 "bc03580aaf93dc51002c8fda21b4d54ae2dcd4ffa3b02b6207eed6a38cd05272"

  url "https://github.com/midom/MacView/releases/download/v#{version}/MacView-#{version}-arm64.dmg"
  name "MacView"
  desc "Native macOS Activity Monitor and Apple Silicon hardware counter telemetry app"
  homepage "https://github.com/midom/MacView"

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "MacView.app"
end
