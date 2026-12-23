#!/bin/zsh
# Offline tests; no audio device is touched.
set -e; cd "${0:a:h}"; mkdir -p build
clang -O2 -Wno-everything Tests/engine_test.c Sources/Engine/engine.c -framework Accelerate -framework CoreAudio -o build/engine_test
clang -O3 -mmacosx-version-min=14.4 -c Sources/Engine/engine.c -o build/engine_t.o
swiftc -O -target $(uname -m)-apple-macos14.4 -module-cache-path build/modules -parse-as-library -import-objc-header Sources/Engine/engine.h Sources/App/{CoreAudio,Settings,VolumeMap,Design,Measure,Tuning}.swift Tests/design_test.swift build/engine_t.o -o build/design_test
build/engine_test; build/design_test
