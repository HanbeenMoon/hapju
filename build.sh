#!/bin/zsh
# Builds build/Hapju.app and build/Hapju.driver.
# HAPJU_SIGN=<codesigning identity> keeps macOS permissions across rebuilds; the default is an ad-hoc signature.
set -e; cd "${0:a:h}"; S=${HAPJU_SIGN:--}; MIN=14.4; mkdir -p build
D=build/Hapju.driver; rm -rf $D; mkdir -p $D/Contents/MacOS; cp Sources/Driver/Info.plist $D/Contents/
clang -O2 -Wall -Wno-multichar -arch arm64 -arch x86_64 -mmacosx-version-min=$MIN -bundle -fvisibility=hidden Sources/Driver/HapjuDriver.c -framework CoreAudio -framework CoreFoundation -o $D/Contents/MacOS/Hapju
A=build/Hapju.app; rm -rf $A; mkdir -p $A/Contents/{MacOS,Resources}; cp Resources/Info.plist $A/Contents/; cp Resources/Hapju.icns $A/Contents/Resources/
cp LICENSE $A/Contents/Resources/ 2>/dev/null || true
clang -O3 -Wall -mmacosx-version-min=$MIN -c Sources/Engine/engine.c -o build/engine.o
clang -O2 -Wall -mmacosx-version-min=$MIN Sources/Watch/watch.c -framework CoreAudio -framework CoreFoundation -o $A/Contents/MacOS/HapjuWatch
swiftc -O -parse-as-library -target $(uname -m)-apple-macos$MIN -module-cache-path build/modules -import-objc-header Sources/Engine/engine.h Sources/App/*.swift build/engine.o -o $A/Contents/MacOS/Hapju
codesign --force -s "$S" $D; codesign --force -s "$S" $A/Contents/MacOS/HapjuWatch; codesign --force -s "$S" $A
echo "built: $A, $D"
