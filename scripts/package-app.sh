#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
rm -rf LoyaltyBase.app
mkdir -p LoyaltyBase.app/Contents/MacOS
cp .build/release/LoyaltyBase LoyaltyBase.app/Contents/MacOS/LoyaltyBase
chmod +x LoyaltyBase.app/Contents/MacOS/LoyaltyBase
cp scripts/Info.plist LoyaltyBase.app/Contents/Info.plist
codesign --force --sign - LoyaltyBase.app
