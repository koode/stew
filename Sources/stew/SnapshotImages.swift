import AppKit
import StewCore

/// Sample request images for the snapshots, drawn in code: mock screenshots of an app
/// window, layout sketches for a question's answers, and a very tall and a very wide
/// image. They go to one folder in the temporary directory, written again on every run,
/// and the panel's image loader is pointed at it.
enum SnapshotImages {
    static let root = NSTemporaryDirectory() + "stew-snapshot-images"
    static let store = RequestImageStore(directory: root + "/images")

    enum Sample: String, CaseIterable {
        case checkout, dashboard, settings, receipt, timeline, sidebar, tabs, single

        var size: (width: Int, height: Int) {
            switch self {
            case .checkout, .dashboard: (1600, 1000)
            case .settings: (1000, 1000)
            case .receipt: (360, 4000)
            case .timeline: (4000, 260)
            case .sidebar, .tabs, .single: (1200, 800)
            }
        }
    }

    /// Writes every sample and points the loader at them. Call once before rendering.
    static func prepare() {
        try? FileManager.default.removeItem(atPath: root)
        try? FileManager.default.createDirectory(atPath: store.directory + "/samples", withIntermediateDirectories: true)
        for sample in Sample.allCases {
            write(sample)
        }
        RequestImageLoader.store = store
    }

    /// A request image for `sample`, on a question's option when both are given.
    static func image(_ sample: Sample, question: Int? = nil, option: Int? = nil) -> RequestImage {
        RequestImage(path: path(sample), width: sample.size.width, height: sample.size.height, question: question, option: option)
    }

    /// An image whose file is not there, as after History outlived it.
    static func missing(width: Int = 1600, height: Int = 1000, question: Int? = nil, option: Int? = nil) -> RequestImage {
        RequestImage(path: store.directory + "/gone/\(width)x\(height).png", width: width, height: height, question: question, option: option)
    }

    private static func path(_ sample: Sample) -> String {
        store.directory + "/samples/\(sample.rawValue).png"
    }

    private static func write(_ sample: Sample) {
        let size = sample.size
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size.width, pixelsHigh: size.height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(sample, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path(sample)))
    }

    // Sample artwork, not UI: these stand in for an agent's screenshots, so their colors
    // are the screenshots' own and not the design layer's.
    private static let paper = NSColor(srgbRed: 0.97, green: 0.97, blue: 0.96, alpha: 1)
    private static let ink = NSColor(srgbRed: 0.16, green: 0.17, blue: 0.2, alpha: 1)
    private static let muted = NSColor(srgbRed: 0.84, green: 0.85, blue: 0.87, alpha: 1)
    private static let accent = NSColor(srgbRed: 0.2, green: 0.45, blue: 0.9, alpha: 1)
    private static let green = NSColor(srgbRed: 0.2, green: 0.65, blue: 0.4, alpha: 1)
    private static let night = NSColor(srgbRed: 0.12, green: 0.13, blue: 0.17, alpha: 1)

    private static func draw(_ sample: Sample, in bounds: CGRect) {
        switch sample {
        case .checkout:
            window(in: bounds, background: paper, bar: muted)
            text("Checkout", at: CGPoint(x: 80, y: bounds.height - 160), size: 64, color: ink)
            for row in 0..<3 {
                fill(CGRect(x: 80, y: bounds.height - 300 - CGFloat(row) * 120, width: 860, height: 90), muted, radius: 14)
            }
            fill(CGRect(x: 1020, y: bounds.height - 660, width: 500, height: 480), .white, radius: 20)
            text("Total  $48.00", at: CGPoint(x: 1060, y: bounds.height - 260), size: 44, color: ink)
            fill(CGRect(x: 1060, y: bounds.height - 620, width: 420, height: 90), accent, radius: 16)
            text("Pay now", at: CGPoint(x: 1190, y: bounds.height - 590), size: 40, color: .white)
        case .dashboard:
            window(in: bounds, background: night, bar: NSColor(white: 0.22, alpha: 1))
            text("Weekly sales", at: CGPoint(x: 80, y: bounds.height - 160), size: 60, color: .white)
            for bar in 0..<9 {
                let height = CGFloat([220, 340, 300, 460, 520, 410, 600, 560, 680][bar])
                fill(CGRect(x: 100 + CGFloat(bar) * 160, y: 100, width: 100, height: height), bar == 8 ? green : accent, radius: 10)
            }
        case .settings:
            window(in: bounds, background: paper, bar: muted)
            for row in 0..<6 {
                let top = bounds.height - 200 - CGFloat(row) * 130
                fill(CGRect(x: 80, y: top, width: 520, height: 44), muted, radius: 10)
                fill(CGRect(x: 760, y: top - 6, width: 150, height: 56), row.isMultiple(of: 2) ? green : muted, radius: 28)
            }
        case .receipt:
            fill(bounds, .white)
            for line in 0..<60 {
                let width = CGFloat([200, 260, 140, 230][line % 4])
                fill(CGRect(x: 40, y: bounds.height - 120 - CGFloat(line) * 64, width: width, height: 22), line % 10 == 0 ? ink : muted, radius: 6)
            }
        case .timeline:
            fill(bounds, paper)
            fill(CGRect(x: 0, y: 120, width: bounds.width, height: 8), muted)
            for mark in 0..<16 {
                let center = CGPoint(x: 120 + CGFloat(mark) * 250, y: 124)
                fill(CGRect(x: center.x - 26, y: center.y - 26, width: 52, height: 52), mark < 11 ? green : muted, radius: 26)
            }
        case .sidebar:
            window(in: bounds, background: paper, bar: muted)
            fill(CGRect(x: 0, y: 0, width: 320, height: bounds.height - 60), muted)
            for row in 0..<5 {
                fill(CGRect(x: 40, y: bounds.height - 160 - CGFloat(row) * 90, width: 220, height: 40), row == 0 ? accent : .white, radius: 10)
            }
            fill(CGRect(x: 400, y: bounds.height - 300, width: 700, height: 160), .white, radius: 16)
        case .tabs:
            window(in: bounds, background: paper, bar: muted)
            for tab in 0..<4 {
                fill(CGRect(x: 80 + CGFloat(tab) * 260, y: bounds.height - 170, width: 220, height: 64), tab == 0 ? accent : muted, radius: 14)
            }
            fill(CGRect(x: 80, y: bounds.height - 560, width: 1040, height: 320), .white, radius: 18)
        case .single:
            window(in: bounds, background: paper, bar: muted)
            for row in 0..<5 {
                fill(CGRect(x: 160, y: bounds.height - 200 - CGFloat(row) * 110, width: 880, height: 76), .white, radius: 14)
            }
        }
    }

    /// An app window: its content color and a title bar with the three window buttons.
    private static func window(in bounds: CGRect, background: NSColor, bar: NSColor) {
        fill(bounds, background)
        fill(CGRect(x: 0, y: bounds.height - 60, width: bounds.width, height: 60), bar)
        let buttons = [
            NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
            NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
            NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1),
        ]
        for (index, color) in buttons.enumerated() {
            fill(CGRect(x: 24 + CGFloat(index) * 36, y: bounds.height - 40, width: 22, height: 22), color, radius: 11)
        }
    }

    private static func fill(_ rect: CGRect, _ color: NSColor, radius: CGFloat = 0) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private static func text(_ string: String, at point: CGPoint, size: CGFloat, color: NSColor) {
        (string as NSString).draw(at: point, withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: color,
        ])
    }
}
