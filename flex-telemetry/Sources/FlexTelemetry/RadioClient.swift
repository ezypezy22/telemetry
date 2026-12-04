import Foundation
import Network
import Observation
import AppKit
import UserNotifications

struct Sample: Codable {
    let t: Date
    let v: Double
}

struct AlertItem: Identifiable, Equatable {
    let id: String   // matches the meter name that raised it
    let message: String
}

/// Lets alert banners show even while Flex Telemetry is the frontmost app.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }
}

/// Transmit statistics accumulated while the app is running.
struct TXStats {
    var count = 0
    var onAir: TimeInterval = 0
    var peakWatts = 0.0
    var peakSWR = 1.0
    var peakTemp: Double?
    var since = Date()
}

struct ClientInfo {
    var program = ""
    var station = ""
    var localPTT = false
}

struct Meter: Identifiable {
    let id: Int
    var src = ""
    var name = ""
    var unit = ""
    var desc = ""
    var num = 0
    var value: Double?
}

/// Thread-safe gate that decides which UDP meter values reach the UI, and how often.
final class MeterFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed: Set<Int> = []
    private var last: [Int: Date] = [:]
    private let minInterval: TimeInterval = 0.5

    func setAllowed(_ ids: Set<Int>) {
        lock.lock(); defer { lock.unlock() }
        allowed = ids
    }

    func accept(_ id: Int, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard allowed.contains(id) else { return false }
        if let t = last[id], now.timeIntervalSince(t) < minInterval { return false }
        last[id] = now
        return true
    }
}

/// Meters shown in the UI (radio-side hardware meters plus a few TX meters).
let watchedMeterNames: Set<String> = [
    "MAINFAN", "PATEMP", "+13.8A", "+13.8B", "PACURRENT", "FWDPWR", "REFPWR", "SWR",
    "MIC", "MICPEAK", "HWALC", "LEVEL", "NOISE_FLOOR", "ALC", "COMPPEAK",
]

@MainActor @Observable
final class RadioClient {
    static let udpPort: UInt16 = 14991
    static let retention: TimeInterval = 24 * 3600
    static let sampleInterval: TimeInterval = 4.5

    var meters: [Int: Meter] = [:]
    /// Long-term history keyed by meter name (ids can change between sessions).
    var history: [String: [Sample]] = [:]
    var status = "Disconnected"
    var connected = false
    var version = ""

    // Radio status (non-meter)
    var model = ""
    var firmware = ""
    var region = ""
    var txState = ""
    var txReason = ""
    var atuStatus = ""
    var atuEnabled = true
    var rfPower: Int?
    var tunePower: Int?
    var maxPower: Int?
    var txFreq: Double?
    var txMode = ""
    var oscState = ""
    var oscLocked: Bool?
    var gnssPresent = false
    var gpsFix = ""
    var gpsStatus = ""
    var gpsTracked = 0
    var gpsVisible = 0
    var gpsGrid = ""
    var gpsAltitude: Double?
    var gpsFreqErrorPPB: Double?
    /// Mac clock minus radio GPS clock, in seconds (smoothed).
    var gpsClockOffset: Double?
    var clients: [String: ClientInfo] = [:]

    // Link health
    var latencyMs: Double?
    var connectedSince: Date?

    var alerts: [AlertItem] = []

    // Derived from meters
    var derived: [String: Double] = [:]
    var txStats = TXStats()
    var txStartedAt: Date?
    var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "radioHost") }
    }

    @ObservationIgnored private var tcp: NWConnection?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private let filter = MeterFilter()
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPings: [Int: Date] = [:]
    @ObservationIgnored private var pingSeq = 1000
    @ObservationIgnored private var alertSince: [String: Date] = [:]
    @ObservationIgnored private let notificationDelegate = NotificationDelegate()

    private static let infoSeq = 3

    init() {
        host = UserDefaults.standard.string(forKey: "radioHost") ?? ""
        UserDefaults.standard.register(defaults: [
            "alertsEnabled": true, "alertTempMax": 70.0, "alertFanMin": 300.0, "alertVoltMin": 12.0, "alertSWRMax": 3.0,
        ])
        if Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.delegate = notificationDelegate
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        loadHistory()
        connect()
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.saveHistory()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveHistory(wait: true) }
        }
    }

    // MARK: History persistence

    private static var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            // Folder keeps its original name ("FlexFan") so history saved before the rename is still found.
            .appendingPathComponent("FlexFan", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: Self.historyURL),
              let saved = try? JSONDecoder().decode([String: [Sample]].self, from: data) else { return }
        let cutoff = Date().addingTimeInterval(-Self.retention)
        history = saved.mapValues { $0.filter { $0.t >= cutoff } }
    }

    private func saveHistory(wait: Bool = false) {
        let snapshot = history
        let url = Self.historyURL
        let write = {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        if wait { write() } else { Task.detached(priority: .utility, operation: write) }
    }

    /// Radio meters, plus values the app computes itself (DC power, efficiency, heat).
    func meter(named name: String) -> Meter? {
        if let v = derived[name] { return Meter(id: -1, src: "APP", name: name, unit: "", desc: "", value: v) }
        // Some names exist more than once (e.g. NOISE_FLOOR on the panadapter and per slice):
        // prefer slice meters, lowest slice first.
        return meters.values.filter { $0.name == name }
            .min { ($0.src == "SLC" ? 0 : 1, $0.num) < ($1.src == "SLC" ? 0 : 1, $1.num) }
    }

    func resetTXStats() {
        txStats = TXStats()
    }

    // MARK: Export

    enum ExportFormat { case csv, json }

    private static let knownUnits = [
        "MAINFAN": "RPM", "PATEMP": "degC", "+13.8A": "Volts", "+13.8B": "Volts",
        "PACURRENT": "Amps", "FWDPWR": "dBm", "REFPWR": "dBm", "SWR": "SWR",
        "MIC": "dBFS", "MICPEAK": "dBFS", "HWALC": "dBFS", "LEVEL": "dBm", "NOISE_FLOOR": "dBm", "ALC": "dBFS", "COMPPEAK": "dBFS", "DCPOWER": "W", "DISSIPATION": "W", "EFFICIENCY": "%",
    ]

    private func unit(for name: String) -> String {
        meters.values.first { $0.name == name }?.unit ?? Self.knownUnits[name] ?? ""
    }

    /// Serialises history in the meters' native units (temperatures in °C, power in dBm).
    /// `since` limits the export to recent samples; nil exports everything retained.
    func exportData(_ format: ExportFormat, since: Date?) -> Data? {
        let iso = ISO8601DateFormatter()
        let cutoff = since ?? .distantPast
        let series = history.mapValues { $0.filter { $0.t >= cutoff } }.filter { !$0.value.isEmpty }
        switch format {
        case .csv:
            let rows = series.flatMap { name, samples in samples.map { (t: $0.t, name: name, v: $0.v) } }
                .sorted { ($0.t, $0.name) < ($1.t, $1.name) }
            var out = "timestamp,meter,value,unit\n"
            for r in rows {
                out += "\(iso.string(from: r.t)),\(r.name),\(String(format: "%.4f", r.v)),\(unit(for: r.name))\n"
            }
            return out.data(using: .utf8)
        case .json:
            var meters: [String: Any] = [:]
            for (name, samples) in series {
                meters[name] = [
                    "unit": unit(for: name),
                    "samples": samples.map { ["t": iso.string(from: $0.t), "v": $0.v] },
                ]
            }
            let doc: [String: Any] = ["exported": iso.string(from: Date()), "host": host, "meters": meters]
            return try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
        }
    }

    // MARK: Connection

    func connect() {
        disconnect()
        guard !host.isEmpty else {
            status = "Enter your radio's IP address and press Connect"
            return
        }
        status = "Connecting to \(host)…"
        startListener()

        let c = NWConnection(host: NWEndpoint.Host(host), port: 4992, using: .tcp)
        tcp = c
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.tcpStateChanged(state, c) }
        }
        c.start(queue: .global())
    }

    func disconnect() {
        retry?.cancel()
        pingTask?.cancel()
        tcp?.cancel()
        tcp = nil
        listener?.cancel()
        listener = nil
        buffer.removeAll()
        connected = false
    }

    private func tcpStateChanged(_ state: NWConnection.State, _ c: NWConnection) {
        guard c === tcp else { return }
        switch state {
        case .ready:
            connected = true
            status = "Connected to \(host)"
            connectedSince = Date()
            receive(c)
            let commands = ["client udpport \(Self.udpPort)", "sub meter all", "info", "sub tx all", "sub atu all", "sub gps all", "sub radio all", "sub client all"]
            for (i, command) in commands.enumerated() { send(command, on: c, seq: i + 1) }
            startPinging(c)
        case .failed(let err):
            lost("Connection failed: \(err.localizedDescription)")
        case .waiting(let err):
            lost("Waiting: \(err.localizedDescription)")
        case .cancelled:
            break
        default:
            break
        }
    }

    private func lost(_ message: String) {
        connected = false
        connectedSince = nil
        latencyMs = nil
        pingTask?.cancel()
        status = message
        tcp?.cancel()
        tcp = nil
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    private func send(_ command: String, on c: NWConnection, seq: Int) {
        c.send(content: "C\(seq)|\(command)\n".data(using: .utf8), completion: .contentProcessed { _ in })
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            Task { @MainActor in
                guard let self, c === self.tcp else { return }
                if let data { self.ingest(data) }
                if done || err != nil {
                    self.lost("Connection closed")
                } else {
                    self.receive(c)
                }
            }
        }
    }

    // MARK: TCP status parsing

    private func ingest(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let line = String(data: lineData, encoding: .utf8) {
                handle(line.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func handle(_ line: String) {
        if line.hasPrefix("V") {
            version = String(line.dropFirst())
        } else if line.hasPrefix("R"), let bar = line.firstIndex(of: "|"), let seq = Int(line[line.index(after: line.startIndex)..<bar]) {
            handleResponse(seq: seq, rest: line[line.index(after: bar)...])
        } else if line.hasPrefix("S"), let bar = line.firstIndex(of: "|") {
            handleStatus(line[line.index(after: bar)...])
        }
    }

    /// `rest` is `<code>|<payload>`.
    private func handleResponse(seq: Int, rest: Substring) {
        if let sent = pendingPings.removeValue(forKey: seq) {
            latencyMs = Date().timeIntervalSince(sent) * 1000
        } else if seq == Self.infoSeq, let bar = rest.firstIndex(of: "|") {
            let info = Self.parseQuotedPairs(rest[rest.index(after: bar)...])
            model = info["model"] ?? model
            firmware = info["software_ver"] ?? firmware
            region = info["region"] ?? region
        }
    }

    private func handleStatus(_ body: Substring) {
        if body.hasPrefix("meter ") {
            parseMeterStatus(body.dropFirst(6))
        } else if body.hasPrefix("interlock ") {
            let kv = Self.pairs(body.dropFirst(10), separator: " ")
            if let v = kv["state"] { txState = v }
            if let v = kv["reason"] { txReason = v }
            trackTX()
            evaluateAlerts()
        } else if body.hasPrefix("atu ") {
            let kv = Self.pairs(body.dropFirst(4), separator: " ")
            if let v = kv["status"] { atuStatus = v }
            if let v = kv["atu_enabled"] { atuEnabled = v == "1" }
        } else if body.hasPrefix("transmit ") {
            let kv = Self.pairs(body.dropFirst(9), separator: " ")
            if let v = kv["rfpower"].flatMap(Int.init) { rfPower = v }
            if let v = kv["tunepower"].flatMap(Int.init) { tunePower = v }
            if let v = kv["max_power_level"].flatMap(Int.init) { maxPower = v }
            if let v = kv["freq"].flatMap(Double.init) { txFreq = v }
            if let v = kv["tx_slice_mode"] { txMode = v }
        } else if body.hasPrefix("radio oscillator ") {
            let kv = Self.pairs(body.dropFirst(17), separator: " ")
            if let v = kv["state"] { oscState = v }
            if let v = kv["locked"] { oscLocked = v == "1" }
            if let v = kv["gnss_present"] { gnssPresent = v == "1" }
        } else if body.hasPrefix("gps "), body.contains("#") {
            // Position (lat/lon) is deliberately not kept.
            let kv = Self.pairs(body.dropFirst(4), separator: "#")
            if let v = kv["fix"] { gpsFix = v }
            if let v = kv["status"] { gpsStatus = v }
            if let v = kv["tracked"].flatMap(Int.init) { gpsTracked = v }
            if let v = kv["visible"].flatMap(Int.init) { gpsVisible = v }
            if let v = kv["grid"] { gpsGrid = v }
            gpsAltitude = kv["altitude"].flatMap { Double($0.split(separator: " ").first ?? "") } ?? gpsAltitude
            gpsFreqErrorPPB = kv["freq_error"].flatMap { Double($0.split(separator: " ").first ?? "") } ?? gpsFreqErrorPPB
            if gpsFix != "NO_FIX", !gpsFix.isEmpty, let t = kv["time"] { updateClockOffset(utc: t) }
        } else if body.hasPrefix("client ") {
            parseClient(body.dropFirst(7))
        }
    }

    private nonisolated static func pairs(_ s: Substring, separator: Character) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: separator) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            out[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        return out
    }

    /// Parses `a=1,b="x,y",c=2`, where commas inside quotes don't split.
    private nonisolated static func parseQuotedPairs(_ s: Substring) -> [String: String] {
        var out: [String: String] = [:]
        var current = ""
        var inQuotes = false
        func flush() {
            if let eq = current.firstIndex(of: "=") {
                out[String(current[..<eq])] = String(current[current.index(after: eq)...]).replacingOccurrences(of: "\"", with: "")
            }
            current = ""
        }
        for ch in s {
            if ch == "\"" { inQuotes.toggle(); current.append(ch) }
            else if ch == "," && !inQuotes { flush() }
            else { current.append(ch) }
        }
        flush()
        return out
    }

    // MARK: History, derived values and TX stats

    private func record(_ name: String, _ value: Double, at now: Date) {
        var h = history[name] ?? []
        if let last = h.last, now.timeIntervalSince(last.t) < Self.sampleInterval { return }
        h.append(Sample(t: now, v: value))
        let cutoff = now.addingTimeInterval(-Self.retention)
        let stale = h.prefix { $0.t < cutoff }.count
        if stale > 0 { h.removeFirst(stale) }
        history[name] = h
    }

    private func trackTX() {
        let transmitting = txState.contains("TRANSMIT")
        let now = Date()
        if transmitting, txStartedAt == nil {
            txStartedAt = now
            txStats.count += 1
        } else if !transmitting, let started = txStartedAt {
            txStats.onAir += now.timeIntervalSince(started)
            txStartedAt = nil
        }
    }

    private func updateDerived(at now: Date) {
        let fwd = meter(named: "FWDPWR")?.value.map { $0 <= 0 ? 0 : pow(10, $0 / 10) / 1000 } ?? 0
        if txStartedAt != nil {
            txStats.peakWatts = max(txStats.peakWatts, fwd)
            if let swr = meter(named: "SWR")?.value { txStats.peakSWR = max(txStats.peakSWR, swr) }
        }
        if let t = meter(named: "PATEMP")?.value { txStats.peakTemp = max(txStats.peakTemp ?? t, t) }

        guard let volts = meters.values.first(where: { $0.name == "+13.8A" })?.value,
              let amps = meters.values.first(where: { $0.name == "PACURRENT" })?.value else { return }
        let dc = volts * amps
        var d: [String: Double] = ["DCPOWER": dc, "DISSIPATION": dc > 5 ? max(dc - fwd, 0) : 0]
        if dc > 20, fwd > 1 { d["EFFICIENCY"] = min(fwd / dc * 100, 100) }
        derived = d
        for (name, value) in d { record(name, value, at: now) }
    }

    // MARK: Clients and clock

    /// `<handle> connected local_ptt=1 program=X station=Y …` or `<handle> disconnected …`
    private func parseClient(_ rest: Substring) {
        let tokens = rest.split(separator: " ", maxSplits: 2)
        guard tokens.count >= 2 else { return }
        let handle = String(tokens[0])
        switch tokens[1] {
        case "connected":
            let kv = tokens.count > 2 ? Self.pairs(tokens[2], separator: " ") : [:]
            clients[handle] = ClientInfo(program: kv["program"] ?? "?", station: kv["station"] ?? "", localPTT: kv["local_ptt"] == "1")
        case "disconnected":
            clients[handle] = nil
        default:
            break
        }
    }

    /// `utc` is like `18:30:54Z`. The radio reports whole seconds, so ±0.5 s is the resolution.
    private func updateClockOffset(utc: String) {
        let parts = utc.dropLast(utc.hasSuffix("Z") ? 1 : 0).split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return }
        let radioSeconds = parts[0] * 3600 + parts[1] * 60 + parts[2]
        let macSeconds = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 86400)
        var d = macSeconds - radioSeconds
        d -= 86400 * (d / 86400).rounded()
        d -= 0.5   // the radio truncates to the whole second
        gpsClockOffset = gpsClockOffset.map { $0 * 0.8 + d * 0.2 } ?? d
    }

    // MARK: Latency

    private func startPinging(_ c: NWConnection) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, c === self.tcp else { return }
                self.pingSeq += 1
                self.pendingPings[self.pingSeq] = Date()
                self.send("ping", on: c, seq: self.pingSeq)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Alerts

    private func evaluateAlerts() {
        let d = UserDefaults.standard
        var active: [AlertItem] = []
        if d.bool(forKey: "alertsEnabled") {
            let tempMax = d.double(forKey: "alertTempMax")
            let fanMin = d.double(forKey: "alertFanMin")
            let voltMin = d.double(forKey: "alertVoltMin")
            let swrMax = d.double(forKey: "alertSWRMax")
            if let t = meter(named: "PATEMP")?.value, t > tempMax {
                active.append(AlertItem(id: "PATEMP", message: String(format: "PA temperature %.1f °C exceeds %.0f °C", t, tempMax)))
            }
            if let f = meter(named: "MAINFAN")?.value, f < fanMin {
                active.append(AlertItem(id: "MAINFAN", message: String(format: "Fan at %.0f RPM, below %.0f RPM", f, fanMin)))
            }
            for (name, title) in [("+13.8A", "PA supply"), ("+13.8B", "CPU supply")] {
                if let v = meter(named: name)?.value, v < voltMin {
                    active.append(AlertItem(id: name, message: String(format: "%@ at %.2f V, below %.1f V", title, v, voltMin)))
                }
            }
            if txState.contains("TRANSMIT"), let swr = meter(named: "SWR")?.value, swr > swrMax {
                active.append(AlertItem(id: "SWR", message: String(format: "SWR %.2f exceeds %.1f while transmitting", swr, swrMax)))
            }
        }

        // A condition must hold for 3 s (two radio-side samples) before it counts.
        let now = Date()
        let activeIDs = Set(active.map(\.id))
        for id in activeIDs where alertSince[id] == nil { alertSince[id] = now }
        for id in alertSince.keys where !activeIDs.contains(id) { alertSince[id] = nil }
        let confirmed = active.filter { now.timeIntervalSince(alertSince[$0.id] ?? now) >= 3 }
        for a in confirmed where !alerts.contains(where: { $0.id == a.id }) { notify(a) }
        if confirmed != alerts { alerts = confirmed }
    }

    private func notify(_ alert: AlertItem) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Flex Telemetry alert"
        content.body = alert.message
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(alert.id)-\(Date().timeIntervalSince1970)", content: content, trigger: nil))
    }

    /// Body looks like `1.src=COD#1.num=1#1.nam=MICPEAK#1.unit=dBFS#2.src=…`
    private func parseMeterStatus(_ body: Substring) {
        if body.contains(" removed") { return }
        for part in body.split(separator: "#") {
            guard let dot = part.firstIndex(of: "."),
                  let id = Int(part[part.startIndex..<dot]),
                  let eq = part.firstIndex(of: "=") else { continue }
            let key = part[part.index(after: dot)..<eq]
            let value = String(part[part.index(after: eq)...])
            var m = meters[id] ?? Meter(id: id)
            switch key {
            case "src": m.src = value
            case "nam": m.name = value
            case "unit": m.unit = value
            case "desc": m.desc = value
            case "num": m.num = Int(value) ?? 0
            default: continue
            }
            meters[id] = m
        }
        filter.setAllowed(Set(meters.values.filter { watchedMeterNames.contains($0.name) }.map(\.id)))
    }

    // MARK: UDP meter stream

    private func startListener() {
        guard let port = NWEndpoint.Port(rawValue: Self.udpPort),
              let l = try? NWListener(using: .udp, on: port) else {
            status = "Could not open UDP port \(Self.udpPort)"
            return
        }
        let filter = self.filter
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .global())
            Self.receiveUDP(conn, filter: filter, owner: self)
        }
        l.start(queue: .global())
        listener = l
    }

    private nonisolated static func receiveUDP(_ conn: NWConnection, filter: MeterFilter, owner: RadioClient?) {
        conn.receiveMessage { data, _, _, err in
            if let data, data.count > 28 {
                let now = Date()
                var updates: [(Int, Int16)] = []
                let payload = data.dropFirst(28)
                var i = payload.startIndex
                while i + 3 < payload.endIndex {
                    let id = Int(payload[i]) << 8 | Int(payload[i + 1])
                    let raw = Int16(bitPattern: UInt16(payload[i + 2]) << 8 | UInt16(payload[i + 3]))
                    if filter.accept(id, now: now) { updates.append((id, raw)) }
                    i += 4
                }
                if !updates.isEmpty {
                    Task { @MainActor in owner?.apply(updates, at: now) }
                }
            }
            if err == nil { receiveUDP(conn, filter: filter, owner: owner) }
        }
    }

    private func apply(_ updates: [(Int, Int16)], at now: Date) {
        for (id, raw) in updates {
            guard var m = meters[id] else { continue }
            let v = Double(raw) / Self.scale(unit: m.unit)
            m.value = v
            meters[id] = m
            record(m.name, v, at: now)
        }
        updateDerived(at: now)
        evaluateAlerts()
    }

    /// Raw VITA-49 meter values are fixed-point; the divisor depends on the unit.
    nonisolated static func scale(unit: String) -> Double {
        switch unit {
        case "Volts", "Amps": return 256
        case "degC", "degF": return 64
        case "dBm", "dB", "dBFS", "SWR": return 128
        default: return 1
        }
    }
}
