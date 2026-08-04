#!/bin/bash
# AppIcon.svg -> AppIcon.icns。图标改动后手动执行一次，icns 随仓库提交
set -euo pipefail
cd "$(dirname "$0")"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# NSImage 可直接读 SVG，免去 rsvg/imagemagick 依赖
cat > "$WORK/render.swift" <<'EOF'
import AppKit
let a = CommandLine.arguments
guard a.count == 4, let px = Int(a[3]), let img = NSImage(contentsOfFile: a[1]) else { exit(2) }
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: px, height: px)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high
img.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
EOF
swiftc -O "$WORK/render.swift" -o "$WORK/render"

SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"
for spec in 16:1 16:2 32:1 32:2 128:1 128:2 256:1 256:2 512:1 512:2; do
    pt=${spec%%:*}; scale=${spec##*:}
    suffix=$([ "$scale" = 2 ] && echo "_${pt}x${pt}@2x" || echo "_${pt}x${pt}")
    "$WORK/render" AppIcon.svg "$SET/icon$suffix.png" $((pt * scale))
done

iconutil -c icns "$SET" -o AppIcon.icns
echo "done: scripts/AppIcon.icns"
