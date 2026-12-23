# Homebrew Cask definition for Scout.
# Before publishing to a tap (e.g., homebrew-scout/Casks/scout.rb):
#   1. Update `version` to match the release tag (without the leading "v").
#   2. Update `sha256` with the checksum for Scout-<version>-universal.dmg
#      from the GitHub Release's SHA256SUMS.txt asset.

cask "scout" do
  version "0.2.0"
  # Checksum for Scout-0.2.0-universal.dmg from v0.2.0 SHA256SUMS.txt.
  sha256 "55b04e2e854d57a08e856175f6b08a75da821d8cb486b00df62e490c121998df"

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
