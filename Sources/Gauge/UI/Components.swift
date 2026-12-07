import SwiftUI
import Charts

/// Small card surface used everywhere.
struct Card<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
}

/// Thin horizontal meter (0...1).
struct Meter: View {
    var value: Double
    var color: Color
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color)
                    .frame(width: max(value > 0 ? height : 0, proxy.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

extension Array where Element == SeriesPoint {
    /// Keeps at most `limit` points (evenly spaced, always including the newest), to keep chart rendering cheap.
    func downsampled(to limit: Int) -> [SeriesPoint] {
        guard count > limit, limit > 1 else { return self }
        let step = Double(count - 1) / Double(limit - 1)
        return (0..<limit).map { self[Int((Double($0) * step).rounded())] }
    }
}

/// Minimal sparkline for compact places (menu bar popover, HUD, rows).
struct Sparkline: View {
    var points: [SeriesPoint]
    var color: Color
    var maxValue: Double? = 100
    var maxPoints = 45
    var body: some View {
        Chart(points.downsampled(to: maxPoints)) { point in
            AreaMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Time", point.date), y: .value("Value", point.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: 0...max(maxValue ?? (points.map(\.value).max() ?? 1), 0.0001))
    }
}

/// Full history chart: recessive grid, 2px line, crosshair + tooltip on hover.
struct HistoryChart: View {
    var title: String
    var points: [SeriesPoint]
    var color: Color
    var format: (Double) -> String
    var maxValue: Double? = 100
    var secondary: [SeriesPoint] = []
    var secondaryLabel: String = ""
    var height: CGFloat = 120
    var maxPoints = 60

    @State private var hover: Date?

    private var shown: [SeriesPoint] { points.downsampled(to: maxPoints) }
    private var shownSecondary: [SeriesPoint] { secondary.downsampled(to: maxPoints) }

    private var upper: Double {
        let peak = max(points.map(\.value).max() ?? 0, secondary.map(\.value).max() ?? 0)
        return maxValue ?? max(peak * 1.15, 1)
    }

    private var hovered: (SeriesPoint, SeriesPoint?)? {
        guard let hover, let nearest = points.min(by: { abs($0.date.timeIntervalSince(hover)) < abs($1.date.timeIntervalSince(hover)) }) else { return nil }
        return (nearest, secondary.first { $0.date == nearest.date })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let (point, second) = hovered {
                    Text(point.date, format: .dateTime.hour().minute().second())
                        .font(.caption2).foregroundStyle(.tertiary)
                    Text(format(point.value)).font(.caption.monospacedDigit().weight(.semibold))
                    if let second {
                        Text("\(secondaryLabel) \(format(second.value))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } else if let last = points.last {
                    Text(format(last.value)).font(.caption.monospacedDigit().weight(.semibold))
                }
            }
            Chart {
                ForEach(shown) { point in
                    AreaMark(x: .value("Time", point.date), y: .value(title, point.value))
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", point.date), y: .value(title, point.value))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                ForEach(shownSecondary) { point in
                    LineMark(x: .value("Time", point.date), y: .value(secondaryLabel, point.value), series: .value("s", secondaryLabel))
                        .foregroundStyle(color.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [3, 3]))
                        .interpolationMethod(.monotone)
                }
                if let (point, _) = hovered {
                    RuleMark(x: .value("Time", point.date))
                        .foregroundStyle(.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", point.date), y: .value(title, point.value))
                        .foregroundStyle(color)
                        .symbolSize(50)
                }
            }
            .chartYScale(domain: 0...upper)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.hour().minute().second())
                        .font(.caption2)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(format(v)).font(.caption2) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let origin = geometry[proxy.plotAreaFrame].origin
                                hover = proxy.value(atX: location.x - origin.x, as: Date.self)
                            case .ended:
                                hover = nil
                            }
                        }
                }
            }
            .frame(height: height)
        }
    }
}

/// Status pill: always an icon + label, never color alone.
struct StatusPill: View {
    enum Level { case good, warning, critical }
    var level: Level
    var text: String

    var body: some View {
        let (symbol, color): (String, Color) = {
            switch level {
            case .good: return ("checkmark.circle.fill", Palette.good)
            case .warning: return ("exclamationmark.triangle.fill", Palette.warning)
            case .critical: return ("xmark.octagon.fill", Palette.critical)
            }
        }()
        return Label(text, systemImage: symbol)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}

struct KindBadge: View {
    var kind: ProcessKind
    var detail: String?
    var body: some View {
        Label(detail.map { "\(kind.rawValue) · \($0)" } ?? kind.rawValue, systemImage: kind.symbol)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

extension ProcessInfo.ThermalState {
    var status: (StatusPill.Level, String) {
        switch self {
        case .nominal: return (.good, "Cool")
        case .fair: return (.good, "Warm")
        case .serious: return (.warning, "Hot · throttling")
        case .critical: return (.critical, "Critical heat")
        @unknown default: return (.good, "Unknown")
        }
    }
}

extension MemoryPressure {
    var status: StatusPill.Level {
        switch self {
        case .normal: return .good
        case .warning: return .warning
        case .critical: return .critical
        }
    }
}
