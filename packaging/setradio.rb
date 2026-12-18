# Homebrew cask. Copy to the tap repo as Casks/setradio.rb (github.com/pascalwhoop/homebrew-tap).
# Update `version` and `sha256` for each release (release.sh prints the sha256).
cask "setradio" do
  version "0.1.0"
  sha256 "REPLACE_WITH_SHA256"

  url "https://github.com/pascalwhoop/setradio/releases/download/v#{version}/SetRadio-#{version}.zip"
  name "SetRadio"
  desc "Menu-bar radio of DJ sets from YouTube recommendations, audio only"
  homepage "https://github.com/pascalwhoop/setradio"

  depends_on formula: ["yt-dlp", "ffmpeg", "deno"]
  depends_on macos: ">= :sonoma"

  app "SetRadio.app"
  binary "#{appdir}/SetRadio.app/Contents/MacOS/SetRadio", target: "setradio"

  zap trash: "~/Library/Application Support/SetRadio"
end
