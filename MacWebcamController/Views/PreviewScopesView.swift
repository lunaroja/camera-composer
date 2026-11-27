import SwiftUI

enum PreviewZebras: String, CaseIterable, Identifiable {
    case off = "Off"
    case highlights = "Highlights ≥95%"
    case shadows = "Shadows ≤5%"

    var id: Self { self }

    func marks(_ level: UInt8) -> Bool {
        switch self {
        case .off: false
        case .highlights: level >= PreviewExposureFrame.highlight
        case .shadows: level <= PreviewExposureFrame.shadow
        }
    }
}

struct PreviewScopesView: View {
    let frame: PreviewExposureFrame
    let histogram: Bool
    let zebras: PreviewZebras
    let magnification: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            if zebras != .off {
                Canvas { context, size in
                    let width = min(size.width, size.height * frame.aspectRatio) * magnification
                    let height = width / frame.aspectRatio
                    let x = (size.width - width) / 2
                    let y = (size.height - height) / 2
                    let cellWidth = width / CGFloat(frame.columns)
                    let cellHeight = height / CGFloat(frame.rows)
                    var mask = Path()
                    for (index, level) in frame.levels.enumerated() where zebras.marks(level) {
                        let column = index % frame.columns
                        let row = index / frame.columns
                        mask.addRect(CGRect(x: x + CGFloat(column) * cellWidth,
                                            y: y + CGFloat(row) * cellHeight,
                                            width: cellWidth, height: cellHeight))
                    }
                    context.clip(to: mask)
                    var stripes = Path()
                    for start in stride(from: -size.height, to: size.width, by: 8) {
                        stripes.move(to: CGPoint(x: start, y: size.height))
                        stripes.addLine(to: CGPoint(x: start + size.height, y: 0))
                    }
                    context.stroke(stripes, with: .color(.black.opacity(0.8)), lineWidth: 4)
                    context.stroke(stripes, with: .color(.yellow), lineWidth: 2)
                }
                .accessibilityLabel(zebras == .highlights ? "Highlight zebras" : "Shadow zebras")
                .accessibilityValue("\(zebras == .highlights ? frame.highlightPercent : frame.shadowPercent) percent")
            }

            if histogram {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Luma histogram")
                    Canvas { context, size in
                        let peak = max(1, frame.histogram.max() ?? 0)
                        let width = size.width / CGFloat(frame.histogram.count)
                        var bars = Path()
                        for (index, count) in frame.histogram.enumerated() {
                            let height = size.height * CGFloat(count) / CGFloat(peak)
                            bars.addRect(CGRect(x: CGFloat(index) * width, y: size.height - height,
                                                width: max(1, width - 1), height: height))
                        }
                        context.fill(bars, with: .color(.white))
                    }
                    .frame(width: 128, height: 45)
                    HStack {
                        Text("Dark")
                        Spacer()
                        Text("Bright")
                    }
                    .frame(width: 128)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)
                .padding(8)
                .background(.black.opacity(0.78), in: .rect(cornerRadius: 6))
                .padding(8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Luma histogram")
                .accessibilityValue("Average brightness \(frame.mean) percent")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}
