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

      tmp_bin="$(mktemp -t underlay-spike.XXXXXX)"
      trap 'rm -f "$tmp_bin"' EXIT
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
    fi
  '';
}
