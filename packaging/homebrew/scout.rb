# Homebrew Cask definition for Scout.
# Before publishing to a tap (e.g., homebrew-scout/Casks/scout.rb):
#   1. Update `version` to match the release tag (without the leading "v").
#   2. Update `sha256` with the checksum for Scout-<version>-universal.dmg
#      from the GitHub Release's SHA256SUMS.txt asset.

cask "scout" do
  version "0.1.0"
  # Checksum for Scout-0.1.0-universal.dmg from v0.1.0 SHA256SUMS.txt.
  sha256 "e3f14969f466ed56b9e9be6e96b496b3799f1836ccc2987290cb4c3a84b924e7"

  url "https://github.com/PraxisMechanica/scout/releases/download/v#{version}/Scout-#{version}-universal.dmg"
  name "Scout"
  desc "Native macOS Cmd+Space launcher built in pure Swift"
  homepage "https://github.com/PraxisMechanica/scout"

  depends_on macos: ">= :sonoma"

  app "Scout.app"

  zap trash: [
    "~/Library/Application Support/Scout",
    "~/Library/Preferences/com.praxismechanica.scout.plist",
  ]
end
