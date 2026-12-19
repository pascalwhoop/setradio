cask "setradio" do
  version "0.1.0"
  sha256 "REPLACE_WITH_SHA256"

  url "https://github.com/pascalwhoop/setradio/releases/download/v#{version}/SetRadio-#{version}.zip"
  name "SetRadio"
  desc "Menu-bar radio of DJ sets from YouTube's Up Next, audio only, cached ahead"
  homepage "https://github.com/pascalwhoop/setradio"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on formula: ["yt-dlp", "ffmpeg", "deno"]
  depends_on macos: ">= :sonoma"

  app "SetRadio.app"
  binary "#{appdir}/SetRadio.app/Contents/MacOS/SetRadio", target: "setradio"

  uninstall quit: "com.pascalwhoop.setradio"

  zap trash: [
    "~/.local/bin/setradio",
    "~/Library/Application Support/SetRadio",
    "~/Library/Caches/com.pascalwhoop.setradio",
    "~/Library/HTTPStorages/com.pascalwhoop.setradio",
    "~/Library/Preferences/com.pascalwhoop.setradio.plist",
    "~/Library/Saved Application State/com.pascalwhoop.setradio.savedState",
  ]

  caveats <<~EOS
    Start it:            open -a SetRadio   (or: setradio play)
    Personal picks:      setradio login chrome   (or brave, edge, firefox, safari)
    Raycast extension:   https://github.com/pascalwhoop/setradio/tree/main/raycast-extension
    Check your setup:    setradio doctor
  EOS
end
