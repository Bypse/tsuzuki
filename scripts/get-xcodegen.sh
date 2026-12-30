#!/bin/bash
# Downloads a pinned XcodeGen and creates the Xcode project. Much faster than Homebrew on GitHub's Macs.
set -euo pipefail
dir=$(mktemp -d)
curl -fsSL --retry 3 -o "$dir/xcodegen.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $dir/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$dir/xcodegen.zip" -d "$dir"
"$dir/xcodegen/bin/xcodegen" generate
