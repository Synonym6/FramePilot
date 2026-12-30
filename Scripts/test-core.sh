#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swiftc --version
mkdir -p .build/test
swiftc -O FramePilot/Processing/MonitorMath.swift Tests/MonitorMathTests.swift -o .build/test/math
.build/test/math
swiftc -O FramePilot/Camera/CameraWire.swift Tests/CameraWireTests.swift -o .build/test/wire
.build/test/wire
swiftc -O FramePilot/UI/MonitorGeometry.swift Tests/MonitorGeometryTests.swift -o .build/test/geometry
.build/test/geometry
swiftc -O FramePilot/UI/CameraQR.swift Tests/CameraQRTests.swift -o .build/test/qr
.build/test/qr

python3 Tests/test_ipa_verifier.py

# Native CoreGraphics/CoreImage comparison; Linux still runs portable math.
if [[ "$(uname -s)" == "Darwin" ]]; then
  swiftc -O FramePilot/Processing/MonitorMath.swift FramePilot/Processing/MonitorSampleRaster.swift Tests/MonitorSampleRasterTests.swift -o .build/test/sample-raster
  .build/test/sample-raster
fi
