import AppKit

/// Draws the menu bar item: power and temperature stacked on the left,
/// upload (red dot) and download (blue dot) speeds stacked on the right.
///
///     18W   ● 2 KB/s
///     57°   ● 9 KB/s
///
/// Column widths are fixed (measured from the widest text the formatters return in practice) so the item doesn't jitter.
enum MenuBarRenderer {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private static let height: CGFloat = 22
    private static let dotSize: CGFloat = 5
    private static let gap: CGFloat = 6

    private static func width(of text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Room for power and temperature: "8.8W" is the widest text below 100 W and 100°, which a base M4 never reaches.
    /// Wider text still fits (the item grows); reserving three digits all the time left a visible gap before the dots.
    private static let leftReserve = width(of: "8.8W")
    /// Widest text `Fmt.speed` can return: at most three digits ("888 MB/s", "8.8 MB/s"). Sizing for more left empty
    /// space between the item and its neighbour.
    private static let rightWidth = ["888 B/s", "888 KB/s", "888 MB/s", "888 GB/s"].map(width(of:)).max() ?? 0

    static func image(power: String, temperature: String, up: String, down: String) -> NSImage {
        let leftTextWidth = max(width(of: power), width(of: temperature))
        let leftWidth = max(leftReserve, leftTextWidth)
        let totalWidth = leftWidth + gap + dotSize + 3 + rightWidth
        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]

            // Two rows, each centred on a quarter of the bar height. All text is digits/caps, so we
            // centre on cap height rather than the (taller) full line box, which would clip the bottom row.
            func centreY(row: Int) -> CGFloat { height * (row == 0 ? 0.75 : 0.25) }
            func textOrigin(row: Int) -> CGFloat { centreY(row: row) - font.capHeight / 2 + font.descender }

            // Both lines share one left edge, and the wider one ends right at the gap, so the space before the dots
            // stays the same; whatever room is spare (at most a decimal point's width) sits at the item's outer edge.
            let leftX = leftWidth - leftTextWidth
            (power as NSString).draw(at: NSPoint(x: leftX, y: textOrigin(row: 0)), withAttributes: attributes)
            (temperature as NSString).draw(at: NSPoint(x: leftX, y: textOrigin(row: 1)), withAttributes: attributes)

            // Dots hug the speed text (left-aligned); the column is fixed-width so the item never resizes.
            let dotX = leftWidth + gap
            let textX = dotX + dotSize + 3
            for (row, (text, color)) in [(up, NSColor.systemRed), (down, NSColor.systemBlue)].enumerated() {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: dotX, y: centreY(row: row) - dotSize / 2, width: dotSize, height: dotSize)).fill()
                (text as NSString).draw(at: NSPoint(x: textX, y: textOrigin(row: row)), withAttributes: attributes)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    static func image(for snapshot: SystemSnapshot) -> NSImage {
        image(power: Fmt.compactWatts(snapshot.energy.systemWatts),
              temperature: Fmt.compactTemperature(snapshot.cpu.temperature),
              up: Fmt.speed(snapshot.network.upBytesPerSecond),
              down: Fmt.speed(snapshot.network.downBytesPerSecond))
    }
}
