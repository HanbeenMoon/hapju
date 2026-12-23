#!/bin/zsh
# Builds and installs Hapju. The output device lives in a system folder, so this asks for your administrator password once.
set -e; cd "${0:a:h}"; ./build.sh
HAL=/Library/Audio/Plug-Ins/HAL; pkill -x Hapju 2>/dev/null && sleep 1 || true
if ! cmp -s build/Hapju.driver/Contents/MacOS/Hapju $HAL/Hapju.driver/Contents/MacOS/Hapju; then
  echo "Installing the output device (sound stops for a second)…"
  sudo rm -rf $HAL/Hapju.driver; sudo cp -R build/Hapju.driver $HAL/; sudo chown -R root:wheel $HAL/Hapju.driver; sudo killall coreaudiod; sleep 2
fi
rm -rf /Applications/Hapju.app; cp -R build/Hapju.app /Applications/; open /Applications/Hapju.app
