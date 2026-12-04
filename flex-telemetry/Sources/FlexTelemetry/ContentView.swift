import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

enum Neon {
    static let cyan = Color(hex: 0x00E5FF)
    static let blue = Color(hex: 0x3D7BFF)
    static let violet = Color(hex: 0xA64DFF)
    static let magenta = Color(hex: 0xFF3DCB)
    static let mint = Color(hex: 0x2BFFB0)
    static let amber = Color(hex: 0xFFB020)
    static let red = Color(hex: 0xFF3B5C)
    static let bgTop = Color(hex: 0x070A14)
    static let bgBottom = Color(hex: 0x0D1424)
}

struct CardSpec: Identifiable {
    let name: String
    let title: String
    let range: ClosedRange<Double>
    /// Colours of the segmented level bar, low to high.
    let bar: [Color]
    /// Colour of the history line and value glow.
    let accent: Color
    /// Smallest Y span (in display units, °C for temperature) the history chart will zoom to.
    let minSpan: Double
    /// Decimal places for min/avg/max readouts.
    let decimals: Int
    var id: String { name }
}

let cardSpecs: [CardSpec] = [
    CardSpec(name: "MAINFAN", title: "Fan", range: 0...6000, bar: [Neon.cyan, Neon.violet], accent: Neon.cyan, minSpan: 200, decimals: 0),
    CardSpec(name: "PATEMP", title: "PA Temperature", range: 20...90, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.amber, minSpan: 4, decimals: 1),
    CardSpec(name: "+13.8A", title: "PA Supply", range: 10...16, bar: [Neon.mint, Neon.cyan], accent: Neon.mint, minSpan: 0.5, decimals: 2),
    CardSpec(name: "+13.8B", title: "CPU Supply", range: 10...16, bar: [Neon.mint, Neon.cyan], accent: Neon.mint, minSpan: 0.5, decimals: 2),
    CardSpec(name: "PACURRENT", title: "PA Current", range: 0...30, bar: [Neon.amber, Neon.red], accent: Neon.amber, minSpan: 2, decimals: 2),
    CardSpec(name: "DCPOWER", title: "DC Input", range: 0...300, bar: [Neon.amber, Neon.red], accent: Neon.amber, minSpan: 20, decimals: 0),
    CardSpec(name: "EFFICIENCY", title: "PA Efficiency", range: 0...100, bar: [Neon.red, Neon.amber, Neon.mint], accent: Neon.mint, minSpan: 10, decimals: 0),
    CardSpec(name: "DISSIPATION", title: "PA Heat", range: 0...200, bar: [Neon.violet, Neon.magenta], accent: Neon.violet, minSpan: 10, decimals: 0),
    CardSpec(name: "FWDPWR", title: "Forward Power", range: 0...100, bar: [Neon.cyan, Neon.blue], accent: Neon.cyan, minSpan: 5, decimals: 2),
    CardSpec(name: "REFPWR", title: "Reflected Power", range: 0...20, bar: [Neon.magenta, Neon.red], accent: Neon.magenta, minSpan: 1, decimals: 2),
    CardSpec(name: "SWR", title: "SWR", range: 1...3, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.violet, minSpan: 0.5, decimals: 2),
    CardSpec(name: "LEVEL", title: "S-Meter", range: -130...(-30), bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.mint, minSpan: 6, decimals: 0),
    CardSpec(name: "NOISE_FLOOR", title: "Noise Floor", range: -140...(-80), bar: [Neon.blue, Neon.cyan], accent: Neon.blue, minSpan: 4, decimals: 0),
    CardSpec(name: "MIC", title: "Mic Level", range: -100...0, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.mint, minSpan: 6, decimals: 1),
    CardSpec(name: "MICPEAK", title: "Mic Peak", range: -100...0, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.cyan, minSpan: 6, decimals: 1),
    CardSpec(name: "ALC", title: "ALC", range: -60...0, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.amber, minSpan: 6, decimals: 1),
    CardSpec(name: "COMPPEAK", title: "Comp Peak", range: -60...0, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.violet, minSpan: 6, decimals: 1),
    CardSpec(name: "HWALC", title: "Hardware ALC", range: -100...0, bar: [Neon.mint, Neon.amber, Neon.red], accent: Neon.blue, minSpan: 6, decimals: 1),
]

/// Tiles that only appear once the radio reports a value for them (slice meters need an open
/// slice; the noise-floor meters need a SmartSDR Plus licence).
let optionalSpecs: Set<String> = ["LEVEL", "NOISE_FLOOR"]

func sMeterText(_ dBm: Double) -> String {
    if dBm >= -73 {
        let over = Int((dBm + 73).rounded())
        return over < 1 ? "S9" : "S9+\(over)"
    }
    return "S\(max(0, Int(((dBm + 127) / 6).rounded())))"
}

let historyWindows: [(label: String, seconds: Double)] = [
    ("5 min", 300), ("1 hr", 3600), ("6 hr", 21600), ("24 hr", 86400),
]

/// Converts a meter's native value into what we display, and formats it.
func display(_ m: Meter, fahrenheit: Bool) -> (value: Double, text: String) {
    guard let v = m.value else { return (0, "—") }
    switch m.name {
    case "MAINFAN": return (v, String(format: "%.0f RPM", v))
    case "PATEMP":
        let d = fahrenheit ? v * 9 / 5 + 32 : v
        return (v, String(format: "%.1f °%@", d, fahrenheit ? "F" : "C"))
    case "FWDPWR", "REFPWR":
        let w = v <= 0 ? 0 : pow(10, v / 10) / 1000
        return (w, w < 10 ? String(format: "%.2f W", w) : String(format: "%.0f W", w))
    case "SWR": return (v, String(format: "%.2f : 1", v))
    case "MIC", "MICPEAK", "HWALC", "ALC", "COMPPEAK": return (v, String(format: "%.1f dBFS", v))
    case "LEVEL": return (v, sMeterText(v))
    case "NOISE_FLOOR": return (v, String(format: "%.0f dBm", v))
    case "DCPOWER", "DISSIPATION": return (v, String(format: "%.0f W", v))
    case "EFFICIENCY": return (v, String(format: "%.0f %%", v))
    case "PACURRENT": return (v, String(format: "%.2f A", v))
    default: return (v, String(format: "%.2f V", v))
    }
}

struct ChartPoint {
    let t: Date
    let v: Double
    let segment: Int
}

/// Trims history to the window, averages it down to at most `maxPoints`, and numbers
/// contiguous runs so gaps (e.g. app not running) are drawn as breaks, not straight lines.
func chartPoints(_ samples: [Sample], window: TimeInterval, convert: (Double) -> Double, maxPoints: Int = 240) -> [ChartPoint] {
    let cutoff = Date().addingTimeInterval(-window)
    let recent = Array(samples.drop { $0.t < cutoff })
    guard !recent.isEmpty else { return [] }
    let step = max(1, recent.count / maxPoints)
    let gap = max(60, window / Double(maxPoints) * 3)
    var out: [ChartPoint] = []
    var segment = 0
    var i = 0
    while i < recent.count {
        let chunk = recent[i..<min(i + step, recent.count)]
        let t = chunk[chunk.startIndex].t
        let v = convert(chunk.reduce(0) { $0 + $1.v } / Double(chunk.count))
        if let prev = out.last, t.timeIntervalSince(prev.t) > gap { segment += 1 }
        out.append(ChartPoint(t: t, v: v, segment: segment))
        i += step
    }
    return out
}

struct ContentView: View {
    @Environment(RadioClient.self) private var radio
    @AppStorage("useFahrenheit") private var fahrenheit = false
    @AppStorage("historyWindow") private var window = 3600.0
    @State private var hostField = ""
    @State private var showAlertSettings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Neon.cyan.opacity(0.25)).frame(height: 1)
            ScrollView {
                VStack(spacing: 16) {
                    AlertBanner()
                    StatusRow()
                    TXStatsRow()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                        ForEach(cardSpecs.filter { !optionalSpecs.contains($0.name) || radio.meter(named: $0.name)?.value != nil }) { card($0) }
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 800, minHeight: 700)
        .background(HUDBackground())
        .background(LandscapeDefault())
        .preferredColorScheme(.dark)
        .onAppear { hostField = radio.host }
    }

    private func card(_ spec: CardSpec) -> some View {
        MeterCard(
            spec: spec,
            meter: radio.meter(named: spec.name),
            history: radio.history[spec.name] ?? [],
            window: window,
            fahrenheit: fahrenheit,
            alert: radio.alerts.contains { $0.id == spec.name }
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("FLEX 8600 // TELEMETRY")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .tracking(2)
                    .foregroundStyle(Neon.cyan)
                    .shadow(color: Neon.cyan.opacity(0.8), radius: 6)
                    .lineLimit(1)
                    .fixedSize()
                HStack(spacing: 6) {
                    Circle().fill(radio.connected ? Neon.mint : Neon.red).frame(width: 7, height: 7)
                        .shadow(color: radio.connected ? Neon.mint : Neon.red, radius: 4)
                    Text(radio.status.uppercased())
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !radio.version.isEmpty {
                        Text("API \(radio.version)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer()
            Picker("History", selection: $window) {
                ForEach(historyWindows, id: \.seconds) { Text($0.label).tag($0.seconds) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)
            Menu("Export") {
                Button("CSV – visible range") { export(.csv, visibleOnly: true) }
                Button("CSV – all history") { export(.csv, visibleOnly: false) }
                Divider()
                Button("JSON – all history") { export(.json, visibleOnly: false) }
            }
            .frame(width: 80)
            Button { showAlertSettings.toggle() } label: {
                Image(systemName: radio.alerts.isEmpty ? "bell" : "bell.badge.fill")
                    .foregroundStyle(radio.alerts.isEmpty ? Color.secondary : Neon.red)
            }
            .help("Alert thresholds")
            .popover(isPresented: $showAlertSettings) { AlertSettingsView() }
            Toggle("°F", isOn: $fahrenheit).toggleStyle(.checkbox)
            TextField("Radio IP", text: $hostField)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
                .onSubmit(reconnect)
            Button("Connect", action: reconnect)
        }
        .padding(12)
    }

    private func export(_ format: RadioClient.ExportFormat, visibleOnly: Bool) {
        let since = visibleOnly ? Date().addingTimeInterval(-window) : nil
        guard let data = radio.exportData(format, since: since) else { return }
        let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)", locale: .current, timeZone: .current, calendar: .current))
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : .json]
        panel.nameFieldStringValue = "flex-telemetry-\(stamp)." + (format == .csv ? "csv" : "json")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func reconnect() {
        radio.host = hostField.trimmingCharacters(in: .whitespaces)
        radio.connect()
    }
}

struct MeterCard: View {
    let spec: CardSpec
    let meter: Meter?
    let history: [Sample]
    let window: TimeInterval
    let fahrenheit: Bool
    let alert: Bool

    var body: some View {
        let shown: (value: Double, text: String) = meter.map { display($0, fahrenheit: fahrenheit) } ?? (0, "—")
        let fraction = meter?.value == nil ? 0 : (min(max(shown.value, spec.range.lowerBound), spec.range.upperBound) - spec.range.lowerBound)
            / (spec.range.upperBound - spec.range.lowerBound)
        let accent = alert ? Neon.red : spec.accent
        VStack(alignment: .leading, spacing: 4) {
            Text((alert ? "⚠ " : "") + spec.title.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(accent.opacity(0.9))
            if spec.name == "MAINFAN" {
                FanGauge(rpm: meter?.value ?? 0, fraction: fraction, size: 128)
                    .frame(maxWidth: .infinity)
            } else {
                RadialDial(fraction: fraction, colors: spec.bar, size: 128, lowLabel: rangeLabel(spec.range.lowerBound), highLabel: rangeLabel(spec.range.upperBound)) {
                    Text(shown.text)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .shadow(color: spec.accent.opacity(0.8), radius: 6)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .frame(width: 80)
                        .offset(y: -2)
                }
                .frame(maxWidth: .infinity)
            }
            historyChart.frame(height: 56)
            statsLine
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(HUDCardBackground(accent: accent))
    }

    /// Min / average / max over the visible history window, in display units.
    @ViewBuilder private var statsLine: some View {
        let cutoff = Date().addingTimeInterval(-window)
        let vals = history.filter { $0.t >= cutoff }.map { plotValue($0.v) }
        if let lo = vals.min(), let hi = vals.max() {
            let avg = vals.reduce(0, +) / Double(vals.count)
            let f = { (v: Double) in String(format: "%.\(spec.decimals)f", v) }
            Text("MIN \(f(lo))  AVG \(f(avg))  MAX \(f(hi))")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func rangeLabel(_ v: Double) -> String {
        let d = spec.name == "PATEMP" && fahrenheit ? v * 9 / 5 + 32 : v
        return String(format: "%g", d)
    }

    private var historyChart: some View {
        let points = chartPoints(history, window: window, convert: plotValue)
        let now = Date.now
        let domain = yDomain(points)
        return Chart {
            ForEach(points.indices, id: \.self) { i in
                AreaMark(
                    x: .value("Time", points[i].t),
                    yStart: .value("Base", domain.lowerBound),
                    yEnd: .value("Value", points[i].v),
                    series: .value("Fill", points[i].segment)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [spec.accent.opacity(0.30), spec.accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                LineMark(
                    x: .value("Time", points[i].t),
                    y: .value("Value", points[i].v),
                    series: .value("Run", points[i].segment)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(spec.accent)
                .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-window)...now)
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .font(.system(size: 9, design: .monospaced))
        .clipped()
        .overlay {
            if points.count < 2 {
                Text("collecting history…").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func yDomain(_ points: [ChartPoint]) -> ClosedRange<Double> {
        guard let lo = points.map(\.v).min(), let hi = points.map(\.v).max() else { return 0...1 }
        let minSpan = spec.minSpan * (spec.name == "PATEMP" && fahrenheit ? 1.8 : 1)
        let span = max(hi - lo, minSpan)
        let mid = (hi + lo) / 2
        return (mid - span * 0.6)...(mid + span * 0.6)
    }

    private func plotValue(_ v: Double) -> Double {
        switch spec.name {
        case "FWDPWR", "REFPWR": return v <= 0 ? 0 : pow(10, v / 10) / 1000
        case "PATEMP": return fahrenheit ? v * 9 / 5 + 32 : v
        default: return v
        }
    }
}

// MARK: - HUD components

struct HUDBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Neon.bgTop, Neon.bgBottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Neon.blue.opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 600)
            RadialGradient(colors: [Neon.violet.opacity(0.12), .clear], center: .bottomLeading, startRadius: 0, endRadius: 500)
            Canvas { ctx, size in
                var grid = Path()
                var x: CGFloat = 0
                while x < size.width { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)); x += 40 }
                var y: CGFloat = 0
                while y < size.height { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)); y += 40 }
                ctx.stroke(grid, with: .color(Neon.cyan.opacity(0.035)), lineWidth: 1)
            }
        }
        .ignoresSafeArea()
    }
}

struct HUDCardBackground: View {
    let accent: Color
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        shape
            .fill(Color.black.opacity(0.35))
            .overlay(shape.stroke(LinearGradient(colors: [accent.opacity(0.65), accent.opacity(0.08), accent.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .overlay(alignment: .topLeading) { CornerBracket().stroke(accent, lineWidth: 2).frame(width: 14, height: 14).padding(4) }
            .overlay(alignment: .bottomTrailing) { CornerBracket().stroke(accent, lineWidth: 2).frame(width: 14, height: 14).rotationEffect(.degrees(180)).padding(4) }
            .shadow(color: accent.opacity(0.12), radius: 12)
    }
}

struct CornerBracket: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return p
    }
}

/// 270° arc dial with tick marks; the caller supplies what goes in the middle.
struct RadialDial<Content: View>: View {
    let fraction: Double
    let colors: [Color]
    let size: CGFloat
    var lowLabel: String?
    var highLabel: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        let k = size / 210
        let stops = colors.count > 1 ? colors : [colors.first ?? .white, colors.first ?? .white]
        let arcGradient = AngularGradient(colors: stops, center: .center, startAngle: .degrees(0), endAngle: .degrees(270))
        let glow = stops.last ?? .white
        let r = size / 2 - 14 * k
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(.white.opacity(0.08), style: StrokeStyle(lineWidth: 12 * k, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(14 * k)
            Circle().trim(from: 0, to: 0.75 * fraction)
                .stroke(arcGradient, style: StrokeStyle(lineWidth: 12 * k, lineCap: .round))
                .rotationEffect(.degrees(135))
                .shadow(color: glow.opacity(0.7), radius: 8 * k)
                .padding(14 * k)
                .animation(.easeOut(duration: 0.8), value: fraction)
            ForEach(0..<28, id: \.self) { i in
                Rectangle()
                    .fill(.white.opacity(i % 3 == 0 ? 0.55 : 0.25))
                    .frame(width: 1.5, height: (i % 3 == 0 ? 8 : 4) * k)
                    .offset(y: -(size / 2 - 3 * k))
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(-135 + Double(i) * 270 / 27))
            }
            if let lowLabel {
                Text(lowLabel).dialLabel(k).offset(x: -r * 0.7071, y: r * 0.7071 + 18 * k)
            }
            if let highLabel {
                Text(highLabel).dialLabel(k).offset(x: r * 0.7071, y: r * 0.7071 + 18 * k)
            }
            content()
        }
        .frame(width: size, height: size)
    }
}

private extension Text {
    func dialLabel(_ k: CGFloat) -> some View {
        font(.system(size: max(8, 9 * k), design: .monospaced)).foregroundStyle(.secondary)
    }
}

struct FanBlades: Shape {
    var count = 7
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        var p = Path()
        for i in 0..<count {
            var blade = Path()
            blade.move(to: CGPoint(x: 0, y: -r * 0.2))
            blade.addQuadCurve(to: CGPoint(x: 0, y: -r), control: CGPoint(x: r * 0.6, y: -r * 0.75))
            blade.addQuadCurve(to: CGPoint(x: 0, y: -r * 0.2), control: CGPoint(x: r * 0.12, y: -r * 0.5))
            let t = CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: .pi * 2 * Double(i) / Double(count))
            p.addPath(blade, transform: t)
        }
        return p
    }
}

/// Integrates the blade angle over time so speed changes never make the fan jump.
final class SpinPhase {
    private var angle = 0.0
    private var last: Date?
    func advance(to now: Date, degreesPerSecond: Double) -> Double {
        if let last { angle = (angle + degreesPerSecond * min(now.timeIntervalSince(last), 0.25)).truncatingRemainder(dividingBy: 360) }
        last = now
        return angle
    }
}

/// Radial dial with a fan in the middle that spins in proportion to the real RPM.
struct FanGauge: View {
    let rpm: Double
    let fraction: Double
    var size: CGFloat = 210
    @State private var phase = SpinPhase()

    var body: some View {
        let k = size / 210
        RadialDial(fraction: fraction, colors: [Neon.cyan, Neon.blue, Neon.violet], size: size, lowLabel: "0", highLabel: "6000") {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let angle = phase.advance(to: ctx.date, degreesPerSecond: rpm / 6000 * 900)
                ZStack {
                    FanBlades()
                        .fill(LinearGradient(colors: [Neon.cyan.opacity(0.9), Neon.blue.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: Neon.cyan.opacity(0.6), radius: 6 * k)
                        .rotationEffect(.degrees(angle))
                    Circle().fill(Neon.bgTop).frame(width: 16 * k, height: 16 * k)
                        .overlay(Circle().stroke(Neon.cyan, lineWidth: 1.5))
                }
                .frame(width: 96 * k, height: 96 * k)
            }
            .offset(y: -22 * k)
            VStack(spacing: 0) {
                Text(String(format: "%.0f", rpm))
                    .font(.system(size: 30 * k, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .shadow(color: Neon.cyan.opacity(0.8), radius: 8)
                Text("RPM")
                    .font(.system(size: 10 * k, weight: .semibold, design: .monospaced))
                    .tracking(3)
                    .foregroundStyle(Neon.cyan.opacity(0.8))
            }
            .offset(y: 62 * k)
        }
    }
}

// MARK: - Status, alerts, settings

struct AlertBanner: View {
    @Environment(RadioClient.self) private var radio

    var body: some View {
        if !radio.alerts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(radio.alerts) { alert in
                    Label(alert.message.uppercased(), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Neon.red)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Neon.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Neon.red.opacity(0.7), lineWidth: 1))
            .shadow(color: Neon.red.opacity(0.35), radius: 10)
        }
    }
}

private func pretty(_ s: String) -> String {
    s.replacingOccurrences(of: "_", with: " ").capitalized
}

private func shortDuration(_ interval: TimeInterval) -> String {
    let s = Int(interval)
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    return "\(s / 3600)h \(s % 3600 / 60)m"
}

struct StatusChip: View {
    let label: String
    let value: String
    var detail: String?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).shadow(color: color, radius: 4)
                Text(value)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text(detail ?? " ")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.35), lineWidth: 1))
    }
}

struct StatusRow: View {
    @Environment(RadioClient.self) private var radio

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 8)], spacing: 8) {
            txChip
            if let p = radio.rfPower {
                StatusChip(label: "TX POWER", value: "\(p) W",
                           detail: "tune \(radio.tunePower ?? 0) W · max \(radio.maxPower ?? 0) W", color: Neon.cyan)
            }
            if let f = radio.txFreq {
                StatusChip(label: "TX FREQ", value: String(format: "%.3f MHz", f), detail: radio.txMode, color: Neon.cyan)
            }
            atuChip
            oscChip
            gpsChip
            if let ppb = radio.gpsFreqErrorPPB, hasGPSFix {
                StatusChip(label: "GNSS FREQ ERR", value: String(format: "%.1f ppb", ppb), detail: "reference vs GNSS", color: Neon.mint)
            }
            if let off = radio.gpsClockOffset, hasGPSFix {
                StatusChip(label: "CLOCK vs MAC", value: String(format: "%+.1f s", off), detail: "GPS UTC, ±0.5 s",
                           color: abs(off) < 1 ? Neon.mint : abs(off) < 5 ? Neon.amber : Neon.red)
            }
            clientsChip
            linkChip
            if !radio.model.isEmpty {
                StatusChip(label: "RADIO", value: radio.model.replacingOccurrences(of: "FLEX-", with: "FLEX "),
                           detail: "fw \(radio.firmware) · \(radio.region)", color: Neon.blue)
            }
        }
    }

    private var hasGPSFix: Bool { !radio.gpsFix.isEmpty && radio.gpsFix != "NO_FIX" }

    private var clientsChip: some View {
        let names = radio.clients.values.map(\.program).sorted()
        return StatusChip(label: "CLIENTS", value: "\(names.count)",
                          detail: names.isEmpty ? "none connected" : names.joined(separator: ", "),
                          color: names.isEmpty ? .gray : Neon.cyan)
    }

    private var txChip: some View {
        let state = radio.txState
        let transmitting = state.contains("TRANSMIT")
        let idle = state == "RECEIVE" || state == "READY"
        let text = transmitting ? "TX" : idle ? "RX" : state.isEmpty ? "—" : pretty(state)
        return StatusChip(label: "STATE", value: text, detail: radio.txReason.isEmpty ? nil : pretty(radio.txReason),
                          color: transmitting ? Neon.red : idle ? Neon.mint : Neon.amber)
    }

    private var atuChip: some View {
        let status = radio.atuStatus
        let color: Color = !radio.atuEnabled ? .gray
            : status.contains("SUCCESS") || status.contains("OK") ? Neon.mint
            : status.contains("FAIL") || status.contains("ERROR") ? Neon.red
            : status.contains("BYPASS") || status.isEmpty ? .gray : Neon.amber
        return StatusChip(label: "ATU", value: status.isEmpty ? "—" : pretty(status),
                          detail: radio.atuEnabled ? nil : "disabled", color: color)
    }

    private var oscChip: some View {
        let locked = radio.oscLocked == true
        return StatusChip(label: "OSCILLATOR",
                          value: radio.oscState.isEmpty ? "—" : "\(radio.oscState.uppercased()) \(locked ? "LOCKED" : "UNLOCKED")",
                          detail: radio.gnssPresent ? "GNSS present" : nil,
                          color: radio.oscLocked == nil ? .gray : locked ? Neon.mint : Neon.amber)
    }

    private var gpsChip: some View {
        let hasFix = !radio.gpsFix.isEmpty && radio.gpsFix != "NO_FIX"
        var detail = "\(radio.gpsTracked)/\(radio.gpsVisible) sats"
        if !radio.gpsGrid.isEmpty { detail += " · \(radio.gpsGrid)" }
        if hasFix, let alt = radio.gpsAltitude { detail += String(format: " · %.0f m", alt) }
        return StatusChip(label: "GPS", value: radio.gpsFix.isEmpty ? "—" : pretty(radio.gpsFix),
                          detail: radio.gpsFix.isEmpty ? nil : detail, color: hasFix ? Neon.mint : Neon.amber)
    }

    private var linkChip: some View {
        let ms = radio.latencyMs
        let color: Color = !radio.connected ? Neon.red : (ms ?? 0) > 50 ? Neon.amber : Neon.mint
        let up = radio.connectedSince.map { "up " + shortDuration(Date().timeIntervalSince($0)) }
        return StatusChip(label: "LINK", value: ms.map { String(format: "%.0f ms", $0) } ?? (radio.connected ? "…" : "DOWN"),
                          detail: up, color: color)
    }
}

struct AlertSettingsView: View {
    @AppStorage("alertsEnabled") private var enabled = true
    @AppStorage("alertTempMax") private var tempMax = 70.0
    @AppStorage("alertFanMin") private var fanMin = 300.0
    @AppStorage("alertVoltMin") private var voltMin = 12.0
    @AppStorage("alertSWRMax") private var swrMax = 3.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Alerts and notifications", isOn: $enabled).font(.headline)
            Divider()
            row("PA temperature above", $tempMax, unit: "°C", range: 30...100, step: 1)
            row("Fan below", $fanMin, unit: "RPM", range: 0...3000, step: 50)
            row("Supply voltage below", $voltMin, unit: "V", range: 8...13, step: 0.1)
            row("SWR above (TX only)", $swrMax, unit: ":1", range: 1.5...10, step: 0.1)
            Text("A condition must last about 3 seconds before it alerts.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(false)
        .padding(16)
        .frame(width: 340)
    }

    private func row(_ label: String, _ value: Binding<Double>, unit: String, range: ClosedRange<Double>, step: Double) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", value: value, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 60)
            Text(unit).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            Stepper("", value: value, in: range, step: step).labelsHidden()
        }
        .opacity(enabled ? 1 : 0.4)
    }
}

private func clockString(_ t: TimeInterval) -> String {
    let s = Int(t)
    if s >= 3600 { return String(format: "%dh %02dm", s / 3600, s % 3600 / 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

struct TXStatsRow: View {
    @Environment(RadioClient.self) private var radio
    @AppStorage("useFahrenheit") private var fahrenheit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TX SESSION")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(2)
                    .foregroundStyle(Neon.cyan.opacity(0.9))
                Spacer()
                Button("Reset", action: radio.resetTXStats)
                    .buttonStyle(.borderless)
                    .font(.system(size: 10, design: .monospaced))
            }
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let s = radio.txStats
                let live = radio.txStartedAt.map { ctx.date.timeIntervalSince($0) } ?? 0
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                    StatusChip(label: "TRANSMISSIONS", value: "\(s.count)",
                               detail: "since " + s.since.formatted(date: .omitted, time: .shortened),
                               color: radio.txStartedAt != nil ? Neon.red : Neon.cyan)
                    StatusChip(label: "ON-AIR TIME", value: clockString(s.onAir + live), color: Neon.cyan)
                    StatusChip(label: "PEAK POWER", value: String(format: "%.1f W", s.peakWatts), color: Neon.cyan)
                    StatusChip(label: "PEAK SWR", value: s.count == 0 ? "—" : String(format: "%.2f : 1", s.peakSWR),
                               color: s.peakSWR > 2 ? Neon.amber : Neon.cyan)
                    StatusChip(label: "PEAK PA TEMP", value: s.peakTemp.map { t in
                        String(format: "%.1f °%@", fahrenheit ? t * 9 / 5 + 32 : t, fahrenheit ? "F" : "C")
                    } ?? "—", color: Neon.amber)
                }
            }
        }
    }
}

/// macOS restores whatever size the window last had (here a full-screen tile), which overrides
/// `defaultSize`. Apply the landscape default once; after that the user's own size is kept.
struct LandscapeDefault: NSViewRepresentable {
    private static let key = "landscapeDefaultApplied.v1"

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window, !UserDefaults.standard.bool(forKey: Self.key) else { return }
            UserDefaults.standard.set(true, forKey: Self.key)
            let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
            let size = NSSize(width: min(1500, screen.width - 80), height: min(780, screen.height - 80))
            let origin = NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
            window.setFrame(NSRect(origin: origin, size: size), display: true, animate: false)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
