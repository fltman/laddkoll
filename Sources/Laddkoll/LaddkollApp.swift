import SwiftUI
import Charts

// MARK: - Model

@MainActor @Observable
final class PowerModel {
    /// Smoothed sample shown everywhere.
    var latest: PowerSample?
    /// Smoothed power samples, one per second, for the scrolling chart.
    var history: [PowerSample] = []
    /// Battery level every 30 s, kept longer, for the charge curve.
    var levels: [(date: Date, level: Double)] = []
    var now = Date()

    static let powerWindow: TimeInterval = 10 * 60
    static let levelWindow: TimeInterval = 3 * 60 * 60
    private static let powerAverage: TimeInterval = 30    // seconds behind the charger figure
    private static let batteryAverage: TimeInterval = 90  // seconds of mAh behind the battery figure
    private static let forecastAverage: TimeInterval = 5 * 60
    /// Unsmoothed readings, one per second, for the last 10 minutes.
    private var raw: [PowerSample] = []

    init() {
        Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func tick() {
        guard let r = PowerReader.read() else { return }
        now = r.date
        raw.append(r)
        raw.removeAll { $0.date < now.addingTimeInterval(-Self.powerWindow) }

        let s = smoothed()
        latest = s
        history.append(s)
        history.removeAll { $0.date < now.addingTimeInterval(-Self.powerWindow) }

        if levels.last.map({ now.timeIntervalSince($0.date) >= 30 }) ?? true {
            levels.append((now, s.level))
            levels.removeAll { $0.date < now.addingTimeInterval(-Self.levelWindow) }
        }
    }

    private func recent(_ seconds: TimeInterval) -> [PowerSample] {
        raw.filter { $0.date >= now.addingTimeInterval(-seconds) }
    }

    /// Battery current in mA from how its capacity actually changed (least-squares slope of mAh over time).
    /// This is the one figure that cannot be fooled by bursts; nil until there is enough of it.
    private func measuredCurrent(over seconds: TimeInterval) -> Double? {
        let pts = recent(seconds)
        guard let first = pts.first, let last = pts.last, last.date.timeIntervalSince(first.date) >= 20 else { return nil }
        let xs = pts.map { $0.date.timeIntervalSince(first.date) }
        let ys = pts.map { Double($0.remainingmAh) }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        let sxx = zip(xs, xs).map { ($0 - mx) * ($1 - mx) }.reduce(0, +)
        guard sxx > 0 else { return nil }
        let sxy = zip(xs, ys).map { ($0 - mx) * ($1 - my) }.reduce(0, +)
        return sxy / sxx * 3600
    }

    /// Averages over time, so that bursts even out. The battery comes from its mAh, the charger from the
    /// mean of its readings, and the computer is what is left, so the three always add up.
    private func smoothed() -> PowerSample {
        let last = raw[raw.count - 1]
        let window = recent(Self.powerAverage)
        func mean(_ f: (PowerSample) -> Double) -> Double { window.map(f).reduce(0, +) / Double(window.count) }
        // The charger now and then reports 15 W for a second; use the value seen most often.
        let watts = Dictionary(grouping: window.compactMap(\.adapterWatts), by: { $0 })
            .max { $0.value.count < $1.value.count }?.key
        let connected = window.filter(\.connected).count * 2 > window.count
        let volts = Double(last.voltage) / 1000

        let mA = measuredCurrent(over: Self.batteryAverage)
        let battery = mA.map { $0 * volts / 1000 } ?? mean(\.battery)
        let wallIn = connected ? mean(\.wallIn) : 0
        let loss = connected ? mean(\.adapterLoss) : 0
        // The ports' output is already smoothed by macOS and refreshed once a minute, so it is taken as is.
        let outputs = last.outputs
        let out = last.outputWatts
        let system = max(0, (connected ? wallIn - battery - loss : -battery) - out)

        return PowerSample(
            date: last.date,
            connected: connected,
            adapterWatts: watts ?? last.adapterWatts,
            adapterVolts: last.adapterVolts,
            adapterAmps: last.adapterAmps,
            wallIn: wallIn,
            system: system,
            outputs: outputs,
            battery: battery,
            adapterLoss: loss,
            percent: last.percent,
            remainingmAh: last.remainingmAh,
            fullmAh: last.fullmAh,
            amperage: mA.map { Int($0) } ?? last.amperage,
            voltage: last.voltage
        )
    }

    /// When the battery reaches 80 % and 100 %, from how fast its capacity rose over the last five minutes.
    /// Charging runs at full speed to about 80 % and then tapers, so the last stretch is counted at half speed.
    var forecast: (at80: Date?, full: Date)? {
        guard let s = latest, s.connected, s.fullmAh > s.remainingmAh,
              let mA = measuredCurrent(over: Self.forecastAverage), mA > 50 else { return nil }
        let knee = 0.8 * Double(s.fullmAh)
        let remaining = Double(s.remainingmAh)
        let full = Double(s.fullmAh)
        if remaining < knee {
            let to80 = (knee - remaining) / mA
            let rest = (full - knee) / (mA * 0.5)
            return (now.addingTimeInterval(to80 * 3600), now.addingTimeInterval((to80 + rest) * 3600))
        }
        // Already tapering: the measured rate already includes some of the slowdown.
        return (nil, now.addingTimeInterval((full - remaining) / (mA * 0.7) * 3600))
    }
}

@main
struct LaddkollApp: App {
    @State private var model = PowerModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            MenuLabel(sample: model.latest)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Menu bar

struct MenuLabel: View {
    let sample: PowerSample?

    var body: some View {
        if let s = sample {
            HStack(spacing: 3) {
                Image(systemName: s.connected ? "bolt.fill" : "battery.50")
                Text(signedWatts(s.battery)).monospacedDigit()
            }
        } else {
            Image(systemName: "bolt.slash")
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    let model: PowerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = model.latest {
                header(s)
                if s.connected { SplitBar(sample: s) }
                rows(s)
                Divider()
                PowerChart(history: model.history, now: model.now, adapterWatts: s.adapterWatts)
                Divider()
                LevelChart(levels: model.levels, current: s.level, now: model.now, forecast: model.forecast)
            } else {
                Text("No battery found.").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 340)
        .transaction { $0.animation = nil }   // redraw in place; animated morphing reads as jitter
    }

    @ViewBuilder
    private func header(_ s: PowerSample) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if s.connected {
                Text(s.adapterWatts.map { "Charger \($0) W" } ?? "Charger").font(.headline)
                if let v = s.adapterVolts, let a = s.adapterAmps {
                    Text(String(format: "%.0f V · %.1f A", v, a)).foregroundStyle(.secondary).font(.caption)
                }
            } else {
                Text("On battery").font(.headline)
            }
            Spacer()
            Text("\(s.percent) %").font(.headline).monospacedDigit()
        }
    }

    @ViewBuilder
    private func rows(_ s: PowerSample) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            if s.connected {
                row("From charger", watts(s.wallIn), .primary)
            }
            row("Computer uses", watts(s.system), .orange)
            ForEach(s.outputs, id: \.port) { o in
                row("To \(o.name ?? "USB device")", watts(o.watts), .blue)
            }
            row(s.battery >= 0 ? "Into battery" : "From battery", signedWatts(s.battery), s.battery >= 0 ? .green : .red)
            if let f = model.forecast {
                row("Full at", "\(clock(f.full)) (in \(duration(f.full.timeIntervalSince(model.now) / 3600)))", .secondary)
            } else if let h = s.hoursToEmpty {
                row("Empty in", "about " + duration(h), .secondary)
            } else if s.connected && s.battery < 0 {
                row("Charging", "no — the computer uses more than the charger gives", .red)
            }
        }
        .font(.callout)
        ForEach(s.outputs, id: \.port) { o in
            Text(portDetail(o)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func portDetail(_ o: PortOutput) -> String {
        var text = String(format: "%@: %.1f V · %.2f A", o.name ?? "USB device", o.volts, o.amps)
        if let max = o.contractWatts, max > 0 { text += String(format: ", port gives at most %.0f W", max) }
        return text + " · updated once a minute"
    }

    private func row(_ label: String, _ value: String, _ color: Color) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().foregroundStyle(color)
                .gridColumnAlignment(.trailing)
        }
    }
}

/// The charger's capacity split into what the computer uses, what goes into the battery, and what is left.
struct SplitBar: View {
    let sample: PowerSample

    var body: some View {
        let system = sample.system
        let devices = sample.outputWatts
        let battery = max(0, sample.battery)
        let used = system + devices + battery + sample.adapterLoss
        let capacity = max(Double(sample.adapterWatts ?? 0), used, 1)
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Rectangle().fill(.orange).frame(width: geo.size.width * system / capacity)
                    Rectangle().fill(.blue).frame(width: geo.size.width * devices / capacity)
                    Rectangle().fill(.green).frame(width: geo.size.width * battery / capacity)
                    Rectangle().fill(.gray.opacity(0.5)).frame(width: geo.size.width * sample.adapterLoss / capacity)
                    Rectangle().fill(.gray.opacity(0.15))
                }
            }
            .frame(height: 14)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 10) {
                legend(.orange, "Computer")
                if devices > 0 { legend(.blue, sample.outputs.onlyElement?.name ?? "USB") }
                legend(.green, "Battery")
                legend(.gray.opacity(0.15), "Unused")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text)
        }
    }
}

/// Power over the last 10 minutes on a fixed time window, so new data enters on the right and old data
/// leaves on the left instead of the whole curve being squeezed.
struct PowerChart: View {
    let history: [PowerSample]
    let now: Date
    let adapterWatts: Int?

    private struct Point: Identifiable {
        let id = UUID()
        let date: Date
        let series: String
        let watts: Double
    }

    var body: some View {
        // The USB line only appears once something has drawn power in the window.
        let showUSB = history.contains { !$0.outputs.isEmpty }
        let points = history.flatMap { s in [
            Point(date: s.date, series: "From charger", watts: s.wallIn),
            Point(date: s.date, series: "Computer", watts: s.system),
            Point(date: s.date, series: "Battery", watts: s.battery),
        ] + (showUSB ? [Point(date: s.date, series: "USB", watts: s.outputWatts)] : []) }
        // Fixed y scale too: the charger's rating, or higher if a value goes past it.
        let top = niceCeil(max(Double(adapterWatts ?? 0), points.map(\.watts).max() ?? 0, 20))
        let bottom = min(0, niceFloor(points.map(\.watts).min() ?? 0))
        VStack(alignment: .leading, spacing: 4) {
            Text("Power, last 10 minutes").font(.caption).foregroundStyle(.secondary)
            Chart(points) {
                LineMark(x: .value("Time", $0.date), y: .value("W", $0.watts))
                    .foregroundStyle(by: .value("Series", $0.series))
            }
            .chartXScale(domain: now.addingTimeInterval(-PowerModel.powerWindow)...now)
            .chartYScale(domain: bottom...top)
            .chartForegroundStyleScale(domain: series(showUSB), range: colors(showUSB))
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute, count: 2)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartYAxis { AxisMarks(position: .leading) { AxisGridLine(); AxisValueLabel() } }
            .chartLegend(position: .bottom)
            .frame(height: 130)
        }
    }

    private func series(_ usb: Bool) -> [String] { ["From charger", "Computer", "Battery"] + (usb ? ["USB"] : []) }
    private func colors(_ usb: Bool) -> [Color] { [Color.primary.opacity(0.5), .orange, .green] + (usb ? [.blue] : []) }
}

/// Battery level over the last hours, with a dashed forecast up to full.
struct LevelChart: View {
    let levels: [(date: Date, level: Double)]
    let current: Double
    let now: Date
    let forecast: (at80: Date?, full: Date)?

    private struct Point: Identifiable {
        let id = UUID()
        let date: Date
        let level: Double
        let kind: String
    }

    var body: some View {
        var points = levels.map { Point(date: $0.date, level: $0.level, kind: "Measured") }
        points.append(Point(date: now, level: current, kind: "Measured"))
        if let f = forecast {
            points.append(Point(date: now, level: current, kind: "Forecast"))
            if let at80 = f.at80 { points.append(Point(date: at80, level: 80, kind: "Forecast")) }
            points.append(Point(date: f.full, level: 100, kind: "Forecast"))
        }
        let start = min(levels.first?.date ?? now, now.addingTimeInterval(-10 * 60))
        let end = max(forecast?.full ?? now, now.addingTimeInterval(10 * 60))

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Battery level").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let f = forecast {
                    Text("full at \(clock(f.full))").font(.caption).foregroundStyle(.green)
                }
            }
            Chart {
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.date), y: .value("%", p.level))
                        .foregroundStyle(by: .value("Kind", p.kind))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: p.kind == "Forecast" ? [4, 3] : []))
                }
                RuleMark(x: .value("Now", now))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...100)
            .chartForegroundStyleScale(["Measured": Color.green, "Forecast": Color.green.opacity(0.6)])
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartYAxis { AxisMarks(position: .leading, values: [0, 20, 50, 80, 100]) { AxisGridLine(); AxisValueLabel() } }
            .chartLegend(.hidden)
            .frame(height: 110)
        }
    }
}

// MARK: - Formatting

func watts(_ w: Double) -> String { String(format: "%.1f W", w) }

func signedWatts(_ w: Double) -> String {
    let r = w.rounded()
    return r > 0 ? String(format: "+%.0f W", r) : r < 0 ? String(format: "−%.0f W", -r) : "0 W"
}

func duration(_ hours: Double) -> String {
    let minutes = Int((hours * 60).rounded())
    return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
}

func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

func niceCeil(_ v: Double) -> Double { (v / 10).rounded(.up) * 10 }
func niceFloor(_ v: Double) -> Double { (v / 10).rounded(.down) * 10 }
