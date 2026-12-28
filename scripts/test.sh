#!/bin/bash
# Runs the tests. "scripts/test.sh windows" also moves real windows; that one is for GitHub's Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build

swiftc Sources/Geometry.swift Tests/GeometryTests.swift -parse-as-library -o build/test-geometry
build/test-geometry

if [ "${1:-}" = "windows" ]; then
    swiftc Sources/{Geometry,Accessibility,Snapper,Docking}.swift Tests/WindowTests.swift -parse-as-library -o build/test-windows
    build/test-windows
fi
