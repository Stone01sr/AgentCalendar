#!/usr/bin/env bash
# Render the Homebrew Cask for AgentCalendar.
# Usage: scripts/render-cask.sh <version> <sha256> [github-repo]
set -euo pipefail

VERSION="${1:?usage: render-cask.sh <version> <sha256> [owner/repo]}"
SHA256="${2:?usage: render-cask.sh <version> <sha256> [owner/repo]}"
REPO="${3:-Stone01sr/AgentCalendar}"

cat << EOF
cask "agentcalendar" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/$REPO/releases/download/v#{version}/AgentCalendar-#{version}-universal.zip"
  name "AgentCalendar"
  desc "Menu bar timeline of Claude Code, Codex and Antigravity quota windows"
  homepage "https://github.com/$REPO"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "AgentCalendar.app"
  binary "#{appdir}/AgentCalendar.app/Contents/MacOS/AgentCalendar", target: "agentcalendar"

  # The app is ad-hoc signed (not notarized); drop the quarantine flag so Gatekeeper lets it launch.
  postflight do
    system_command "/usr/bin/xattr",
                   args:         ["-dr", "com.apple.quarantine", "#{appdir}/AgentCalendar.app"],
                   must_succeed: false
  end

  uninstall launchctl: "com.agentcalendar.collector",
            quit:      "com.agentcalendar.app"

  zap trash: [
    "~/.config/agent-calendar",
    "~/Library/Application Support/AgentCalendar",
    "~/Library/LaunchAgents/com.agentcalendar.collector.plist",
    "~/Library/Logs/AgentCalendar",
    "~/Library/Preferences/com.agentcalendar.app.plist",
  ]
end
EOF
