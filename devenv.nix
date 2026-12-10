{ pkgs, ... }:

{
  packages = [
    pkgs.git
    pkgs.python3
  ];

  # Native Apple Xcode / Command Line Tools supply `swiftc` and the macOS SDK
  # frameworks (AppKit, CoreText, IOSurface, Metal, QuartzCore).
  enterTest = ''
    set -euo pipefail

    python3 -m unittest discover -s spike -p 'test_*.py' -v
    python3 -m unittest discover -s scripts -p 'test_*.py' -v

    if [ "$(uname -s)" = "Darwin" ] && command -v /usr/bin/swiftc >/dev/null 2>&1; then
      testing_plugins="$(env -u SDKROOT -u DEVELOPER_DIR /usr/bin/xcode-select -p)/usr/lib/swift/host/plugins/testing"
      if [ -d "$testing_plugins" ]; then
        env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET \
          /usr/bin/swift test -Xswiftc -plugin-path -Xswiftc "$testing_plugins"
      else
        env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET \
          /usr/bin/swift test
      fi

      bin_dir="$(env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift build --show-bin-path)"
      python3 scripts/audit_bundle.py "$bin_dir/Underlay" "$bin_dir/underlay-cli"

      tmp_bin="$(mktemp -t underlay-spike.XXXXXX)"
      tmp_peek="$(mktemp -t underlay-peek-spike.XXXXXX)"
      trap 'rm -f "$tmp_bin" "$tmp_peek"' EXIT
      env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET \
        /usr/bin/swiftc -O -swift-version 5 \
        -framework AppKit \
        -framework CoreGraphics \
        -framework CoreText \
        -framework CoreVideo \
        -framework IOSurface \
        -framework Metal \
        -framework QuartzCore \
        spike/DesktopSpike.swift -o "$tmp_bin"
      "$tmp_bin" --mode shell --interval-ms 1000 --duration-s 1 --json >/dev/null

      env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET \
        /usr/bin/swiftc -O -swift-version 5 \
        -framework AppKit \
        -framework Carbon \
        -framework CoreGraphics \
        -framework QuartzCore \
        spike/PeekSpike.swift -o "$tmp_peek"
      python3 scripts/audit_bundle.py "$tmp_peek"
      "$tmp_peek" --mode bounded --cycles 1 --json >/dev/null
    fi
  '';
}
