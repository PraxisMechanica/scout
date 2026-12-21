# Homebrew Cask template for Scout.
# Before publishing to a tap (e.g., homebrew-scout/Casks/scout.rb):
#   1. Update `version` to match the release tag (without the leading "v").
#   2. Replace `sha256` below with the checksum for Scout-<version>-universal.dmg
#      from the GitHub Release's SHA256SUMS.txt asset once a tagged release runs.

cask "scout" do
  version "0.1.0"
  # Replace once a tagged GitHub Release produces SHA256SUMS.txt.
  sha256 "REPLACE_WITH_SHA256_FROM_RELEASE"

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
