#!/bin/zsh
# Removes everything Hapju installed, including its settings.
L=io.github.hanbeenmoon.hapju.watch; launchctl bootout gui/$(id -u)/$L 2>/dev/null; rm -f ~/Library/LaunchAgents/$L.plist
pkill -x Hapju && sleep 1; rm -rf /Applications/Hapju.app ~/Library/Application\ Support/Hapju
sudo rm -rf /Library/Audio/Plug-Ins/HAL/Hapju.driver && sudo killall coreaudiod; echo "Hapju removed."
