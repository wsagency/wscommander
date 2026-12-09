cask "ws-commander" do
  version "1.0.15"
  sha256 "de6312e03c55a785798012460af066a44d23ff1d29591cc16b18784cada6e858"

  url "https://github.com/wsagency/wscommander/releases/download/v#{version}/WS-Commander-#{version}-universal-notarized.zip"
  name "WS Commander"
  desc "Dual-pane file manager with FTP/SFTP, archives and a built-in MCP server"
  homepage "https://wscommander.com/"

  # Every 1.0.x build is published as a GitHub pre-release, so the default
  # `:github_latest` strategy finds nothing. Match the newest non-draft release.
  livecheck do
    url :url
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :github_releases do |json, regex|
      json.map do |release|
        next if release["draft"]

        match = release["tag_name"]&.match(regex)
        next if match.blank?

        match[1]
      end
    end
  end

  auto_updates true
  depends_on macos: :ventura

  app "WS Commander.app"
  binary "#{appdir}/WS Commander.app/Contents/Resources/bin/wsc"

  uninstall quit: "io.wsagency.Wscommander"

  zap trash: [
    "~/Library/Application Support/Wscommander",
    "~/Library/Caches/io.wsagency.Wscommander",
    "~/Library/HTTPStorages/io.wsagency.Wscommander",
    "~/Library/Preferences/io.wsagency.Wscommander.plist",
    "~/Library/Saved Application State/io.wsagency.Wscommander.savedState",
    "~/Library/WebKit/io.wsagency.Wscommander",
  ]
end
