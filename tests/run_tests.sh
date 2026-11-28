#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p tests/bin

CXX_FLAGS=(
  -std=c++17
  -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
  -DTESTING
  -IEngine -IEngine/platforms -IApp/Core
)

echo "==> [1/3] Compiling & running C++ Engine tests..."
clang++ "${CXX_FLAGS[@]}" \
  tests/test_engine.cpp \
  Engine/Engine.cpp Engine/Vietnamese.cpp Engine/SmartSwitchKey.cpp \
  -o tests/bin/test_engine
./tests/bin/test_engine

echo "==> [2/3] Compiling & running Core EventTap/AppContext/LayoutCompat tests..."
clang++ "${CXX_FLAGS[@]}" \
  -fobjc-arc -ObjC++ \
  tests/test_core.mm \
  App/Core/AppContext.mm App/Core/LayoutCompat.mm App/Core/EventTapCore.mm \
  Engine/Engine.cpp Engine/Vietnamese.cpp Engine/SmartSwitchKey.cpp \
  -framework Cocoa -framework Carbon -framework ApplicationServices \
  -o tests/bin/test_core
./tests/bin/test_core

echo "==> [3/3] Compiling & running Swift Model tests..."
swiftc -parse-as-library \
  -framework AppKit -framework Carbon -framework IOKit \
  App/Model/Hotkey.swift App/Model/SecureInputMonitor.swift tests/test_swift.swift \
  -o tests/bin/test_swift
./tests/bin/test_swift

echo "==> All Nevikey 1.0 unit test suites PASSED."
