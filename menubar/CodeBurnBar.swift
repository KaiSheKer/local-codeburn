import AppKit
import Foundation
import SwiftUI

// MARK: - Data Models

struct MenubarPayload: Decodable {
    let now: String
    let today: String
    let month: String
    let port: Int?
    var quotas: [AgentQuota]?
    let periods: [String: PeriodBlock]
    let heatmap: [HeatmapDay]
    let year_summary: YearSummary
}

struct AgentQuota: Decodable, Identifiable {
    var id: String { agent }
    let agent: String
    let short: String
    let name: String
    let plan: String
    let windows: [QuotaWindow]
    let footnote: String
}

struct QuotaWindow: Decodable, Identifiable {
    var id: String { label }
    let label: String
    let used_pct: Double?
    let detail: String
    let reset_ms: Int64
    let is_reset: Bool
}

struct PeriodBlock: Decodable {
    let total: BucketStats
    let tools: [ToolEntry]
    let models: [ModelEntry]
}

struct BucketStats: Decodable {
    let calls: Int
    let uncached_input: Int64
    let cache_write: Int64
    let cache_read: Int64
    let output: Int64
    let total: Int64
    let cost: Double
    let priced_tokens: Int64
    let hit: Double?
}

struct ToolEntry: Decodable, Identifiable {
    var id: String { tool }
    let tool: String
    let name: String
    let short: String
    let color: String
    let total: Int64
    let cost: Double
    let calls: Int
    let hit: Double?
    let token_share: Double
}

struct ModelEntry: Decodable, Identifiable {
    var id: String { model }
    let model: String
    let label: String
    let family: String
    let total: Int64
    let cost: Double
    let calls: Int
    let hit: Double?
    let priced: Bool
    let token_share: Double
    let tools: [String]
}

struct HeatmapDay: Decodable {
    let date: String
    let total: Int64
    let cost: Double
    let calls: Int
    let top: [TopPair]
}

struct TopPair: Decodable {
    let name: String
    let total: Int64

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        name = try c.decode(String.self)
        total = try c.decode(Int64.self)
    }
}

struct YearSummary: Decodable {
    let total: Int64
    let cost: Double
    let calls: Int
    let active_days: Int
    let streak: Int
    let peak_date: String?
    let peak_total: Int64
}

// MARK: - Formatting Helpers

enum Fmt {
    static func tokens(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: "%.2fB", d / 1e9) }
        if d >= 1e8 { return String(format: "%.0fM", d / 1e6) }
        if d >= 1e6 { return String(format: "%.1fM", d / 1e6) }
        if d >= 1e5 { return String(format: "%.0fK", d / 1e3) }
        if d >= 1e3 { return String(format: "%.1fK", d / 1e3) }
        return "\(n)"
    }

    static func tokensCN(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e8 { return String(format: "%.2f亿", d / 1e8) }
        if d >= 1e6 { return String(format: "%.0f万", d / 1e4) }
        if d >= 1e4 { return String(format: "%.1f万", d / 1e4) }
        return NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    static func cost(_ c: Double) -> String {
        if c >= 1000 {
            return "$" + (NumberFormatter.localizedString(from: NSNumber(value: Int(round(c))), number: .decimal))
        }
        if c >= 0.01 { return String(format: "$%.2f", c) }
        if c > 0 { return String(format: "$%.3f", c) }
        return "$0.00"
    }

    static func costShort(_ c: Double) -> String {
        if c >= 100 { return String(format: "$%.0f", c) }
        if c >= 1 { return String(format: "$%.1f", c) }
        if c > 0 { return String(format: "$%.2f", c) }
        return ""
    }

    static func calls(_ n: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    static func callsCompact(_ n: Int) -> String {
        let d = Double(n)
        if d >= 1e6 { return String(format: "%.1fM", d / 1e6) }
        if d >= 1e5 { return String(format: "%.0fK", d / 1e3) }
        if d >= 1e3 { return String(format: "%.1fK", d / 1e3) }
        return "\(n)"
    }

    static func costAxis(_ c: Double) -> String {
        if c >= 1e6 { return String(format: "$%.1fM", c / 1e6) }
        if c >= 1e4 { return String(format: "$%.0fK", c / 1e3) }
        if c >= 1e3 { return String(format: "$%.1fK", c / 1e3) }
        if c >= 100 { return String(format: "$%.0f", c) }
        if c >= 1 { return String(format: "$%.1f", c) }
        if c > 0 { return String(format: "$%.2f", c) }
        return "$0"
    }

    static func familyColor(_ family: String) -> Color {
        switch family {
        case "Gemini": return Color(red: 0.38, green: 0.65, blue: 0.98)
        case "Claude": return Color(red: 0.98, green: 0.62, blue: 0.14)
        case "OpenAI": return Color(red: 0.20, green: 0.83, blue: 0.60)
        case "Hunyuan": return Color(red: 0.22, green: 0.74, blue: 0.97)
        case "StepFun": return Color(red: 0.98, green: 0.44, blue: 0.52)
        case "DeepSeek": return Color(red: 0.51, green: 0.55, blue: 0.97)
        case "Qwen": return Color(red: 0.75, green: 0.52, blue: 0.99)
        default: return Color(red: 0.58, green: 0.64, blue: 0.72)
        }
    }

    static func toolColor(_ short: String) -> Color {
        switch short.uppercased() {
        case "AGY": return Color(red: 0.38, green: 0.65, blue: 0.98)
        case "CC": return Color(red: 0.98, green: 0.62, blue: 0.14)
        case "CDX": return Color(red: 0.20, green: 0.83, blue: 0.60)
        case "WB": return Color(red: 0.75, green: 0.52, blue: 0.99)
        default: return Color.secondary
        }
    }
}

// MARK: - History Activity View Enums

enum HistoryViewMode: String, CaseIterable, Identifiable {
    case heatmap
    case line
    case bar

    var id: String { rawValue }
    var label: String {
        switch self {
        case .heatmap: return "热力图"
        case .line: return "折线图"
        case .bar: return "柱状图"
        }
    }
    var symbol: String {
        switch self {
        case .heatmap: return "square.grid.3x3.fill"
        case .line: return "chart.xyaxis.line"
        case .bar: return "chart.bar.fill"
        }
    }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case d7 = "7d"
    case d30 = "30d"
    case d90 = "90d"
    case month = "month"
    case all = "all"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .d7: return "7天"
        case .d30: return "30天"
        case .d90: return "90天"
        case .month: return "本月"
        case .all: return "全部"
        }
    }
    var summaryPrefix: String {
        switch self {
        case .d7: return "近7天"
        case .d30: return "近30天"
        case .d90: return "近90天"
        case .month: return "本月"
        case .all: return "全部"
        }
    }
}

enum HistoryMetric: String, CaseIterable, Identifiable {
    case tokens
    case cost
    case calls

    var id: String { rawValue }
    var label: String {
        switch self {
        case .tokens: return "Token"
        case .cost: return "花费"
        case .calls: return "次数"
        }
    }
    var accent: Color {
        switch self {
        case .tokens: return Color(red: 0.224, green: 0.827, blue: 0.325) // emerald
        case .cost: return Color(red: 0.980, green: 0.680, blue: 0.200)   // amber
        case .calls: return Color(red: 0.350, green: 0.720, blue: 0.990)  // sky
        }
    }
    func value(of day: HeatmapDay?) -> Double {
        guard let d = day else { return 0 }
        switch self {
        case .tokens: return Double(d.total)
        case .cost: return d.cost
        case .calls: return Double(d.calls)
        }
    }
    func format(_ v: Double) -> String {
        switch self {
        case .tokens: return Fmt.tokens(Int64(max(0, round(v))))
        case .cost: return Fmt.cost(max(0, v))
        case .calls: return Fmt.callsCompact(Int(max(0, round(v)))) + "次"
        }
    }
    func formatAxis(_ v: Double) -> String {
        if v <= 0 {
            return self == .cost ? "$0" : "0"
        }
        switch self {
        case .tokens: return Fmt.tokens(Int64(max(0, round(v))))
        case .cost: return Fmt.costAxis(max(0, v))
        case .calls: return Fmt.callsCompact(Int(max(0, round(v))))
        }
    }
}

enum HistoryScaleMode: String, CaseIterable, Identifiable {
    case auto
    case linear
    case log

    var id: String { rawValue }
}

// MARK: - Data Store (Sidecar HTTP first, offline engine.py fallback)

@MainActor
final class UsageStore: ObservableObject {
    @Published var payload: MenubarPayload?
    @Published var selectedPeriod: String = "today"
    @Published var isRefreshing: Bool = false
    @Published var clearGlass: Bool = false
    @Published var statusNote: String = ""

    @Published var historyView: HistoryViewMode {
        didSet { UserDefaults.standard.set(historyView.rawValue, forKey: "cb.history.view") }
    }
    @Published var historyRange: HistoryRange {
        didSet { UserDefaults.standard.set(historyRange.rawValue, forKey: "cb.history.range") }
    }
    @Published var historyMetric: HistoryMetric {
        didSet { UserDefaults.standard.set(historyMetric.rawValue, forKey: "cb.history.metric") }
    }
    @Published var historyScale: HistoryScaleMode {
        didSet { UserDefaults.standard.set(historyScale.rawValue, forKey: "cb.history.scale") }
    }
    @Published var historyShowMA7: Bool {
        didSet { UserDefaults.standard.set(historyShowMA7, forKey: "cb.history.ma7") }
    }

    init() {
        let ud = UserDefaults.standard
        historyView = HistoryViewMode(rawValue: ud.string(forKey: "cb.history.view") ?? "") ?? .heatmap
        historyRange = HistoryRange(rawValue: ud.string(forKey: "cb.history.range") ?? "") ?? .all
        historyMetric = HistoryMetric(rawValue: ud.string(forKey: "cb.history.metric") ?? "") ?? .tokens
        historyScale = HistoryScaleMode(rawValue: ud.string(forKey: "cb.history.scale") ?? "") ?? .auto
        historyShowMA7 = ud.object(forKey: "cb.history.ma7") == nil ? true : ud.bool(forKey: "cb.history.ma7")
    }

    var onTitleUpdate: ((String) -> Void)?
    var onGlassStyleChange: ((Bool) -> Void)?

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var runtimePath: URL {
        home.appendingPathComponent(".gemini/antigravity/plugin_data/local-codeburn/runtime.json")
    }
    private var engineScript: String {
        home.appendingPathComponent(".gemini/config/plugins/local-codeburn/src/engine.py").path
    }
    private var pythonBin: String {
        FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3")
            ? "/opt/homebrew/bin/python3"
            : "/usr/bin/python3"
    }

    private var timer: Timer?

    func startPolling() {
        refresh(rebuild: false)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh(rebuild: false)
            }
        }
    }

    func toggleGlassStyle() {
        clearGlass.toggle()
        onGlassStyleChange?(clearGlass)
    }

    func currentPort() -> Int? {
        if let p = payload?.port { return p }
        guard let data = try? Data(contentsOf: runtimePath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = obj["port"] as? Int
        else { return nil }
        return port
    }

    func openWebDashboard(date: String? = nil) {
        guard let port = currentPort() else {
            statusNote = "Antigravity 未运行，无法打开 Web 看板"
            return
        }
        var urlStr = "http://127.0.0.1:\(port)/"
        if let date {
            urlStr += "?tab=trends&range=30d&date=\(date)"
        }
        if let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
        }
    }

    func openTerminalCodeburn() {
        let bin = "/opt/homebrew/bin/codeburn"
        guard FileManager.default.isExecutableFile(atPath: bin) else { return }
        let script = "tell application \"Terminal\" to do script \"\(bin) report\" & activate"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    private var configPath: URL {
        home.appendingPathComponent(".gemini/antigravity/plugin_data/local-codeburn/config.json")
    }

    func setWorkBuddyBudget(usd: Double?) {
        let cfgURL = configPath
        let py = pythonBin
        let eng = engineScript
        let wbMonth = payload?.periods["month"]?.tools.first(where: { $0.tool == "workbuddy" })
        let wbTok = wbMonth?.total ?? 0
        let wbCost = wbMonth?.cost ?? 0.0

        Task.detached(priority: .userInitiated) {
            var root: [String: Any] = [:]
            if let data = try? Data(contentsOf: cfgURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                root = obj
            }
            var budgets = (root["budgets"] as? [String: Any]) ?? [:]
            if let usd, usd > 0 {
                budgets["workbuddy_monthly_usd"] = usd
            } else {
                budgets.removeValue(forKey: "workbuddy_monthly_usd")
            }
            root["budgets"] = budgets
            try? FileManager.default.createDirectory(
                at: cfgURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let encoded = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                let tmp = cfgURL.appendingPathExtension("tmp")
                try? encoded.write(to: tmp, options: .atomic)
                _ = try? FileManager.default.replaceItemAt(cfgURL, withItemAt: tmp)
            }

            let freshQuotas = Self.fetchQuotasOnly(
                pythonBin: py,
                engineScript: eng,
                wbTokens: wbTok,
                wbCost: wbCost
            )
            await MainActor.run {
                if let freshQuotas, var cur = self.payload {
                    cur.quotas = freshQuotas
                    self.payload = cur
                    self.statusNote = usd != nil ? "WorkBuddy 预算已更新" : "已清除 WorkBuddy 预算"
                }
            }
        }
    }

    func refresh(rebuild: Bool) {
        guard !isRefreshing else { return }
        isRefreshing = true
        if rebuild { statusNote = "正在重建本地缓存…" }

        let rtPath = runtimePath
        let py = pythonBin
        let eng = engineScript

        Task.detached(priority: .userInitiated) {
            let fetched: MenubarPayload? = await Self.fetchPayload(
                runtimePath: rtPath,
                pythonBin: py,
                engineScript: eng,
                rebuild: rebuild
            )
            await MainActor.run {
                self.isRefreshing = false
                if let fetched {
                    self.payload = fetched
                    self.statusNote = rebuild ? "缓存已重建" : ""
                    if let today = fetched.periods["today"]?.total {
                        let tok = today.total > 0 ? Fmt.tokens(today.total) : "0"
                        let c = Fmt.costShort(today.cost)
                        self.onTitleUpdate?(c.isEmpty ? tok : "\(tok) · \(c)")
                    }
                } else {
                    self.statusNote = "读取本地数据失败"
                }
            }
        }
    }

    nonisolated private static func fetchQuotasOnly(
        pythonBin: String,
        engineScript: String,
        wbTokens: Int64,
        wbCost: Double
    ) -> [AgentQuota]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonBin)
        proc.arguments = [
            engineScript,
            "--quotas-json",
            "--wb-tokens", String(wbTokens),
            "--wb-cost", String(format: "%.6f", wbCost),
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0,
               let decoded = try? JSONDecoder().decode([AgentQuota].self, from: data)
            {
                return decoded
            }
        } catch {}
        return nil
    }

    nonisolated private static func fetchPayload(
        runtimePath: URL,
        pythonBin: String,
        engineScript: String,
        rebuild: Bool
    ) async -> MenubarPayload? {
        // 1. Try running sidecar HTTP server first (millisecond response)
        if !rebuild,
           let rtData = try? Data(contentsOf: runtimePath),
           let obj = try? JSONSerialization.jsonObject(with: rtData) as? [String: Any],
           let port = obj["port"] as? Int,
           let url = URL(string: "http://127.0.0.1:\(port)/api/menubar-data")
        {
            var req = URLRequest(url: url, timeoutInterval: 2.0)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               var decoded = try? JSONDecoder().decode(MenubarPayload.self, from: data)
            {
                let wbMonth = decoded.periods["month"]?.tools.first(where: { $0.tool == "workbuddy" })
                if let freshQuotas = fetchQuotasOnly(
                    pythonBin: pythonBin,
                    engineScript: engineScript,
                    wbTokens: wbMonth?.total ?? 0,
                    wbCost: wbMonth?.cost ?? 0.0
                ) {
                    decoded.quotas = freshQuotas
                }
                return decoded
            }
        }

        // 2. Fallback: run local engine.py directly (works even when Antigravity is closed)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonBin)
        var args = [engineScript, "--menubar-json"]
        if rebuild { args.append("--rebuild-cache") }
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0,
               let decoded = try? JSONDecoder().decode(MenubarPayload.self, from: data)
            {
                return decoded
            }
        } catch {}
        return nil
    }
}

// MARK: - Multi-View History Activity Card (Heatmap / Line + MA7 / Bar)

struct HeatmapCellInfo {
    let date: String
    let isOutOfRange: Bool
    let level: Int
    let day: HeatmapDay?
}

struct HistoryDayPoint {
    let index: Int
    let date: String
    let shortDate: String
    let value: Double
    let ma7: Double
    let day: HeatmapDay?
}

struct HistoryBarBucket {
    let index: Int
    let startDate: String
    let endDate: String
    let axisLabel: String
    let hoverRangeLabel: String
    let value: Double
    let totalTokens: Int64
    let totalCost: Double
    let totalCalls: Int
    let activeDays: Int
    let isWeekly: Bool
    let peakDate: String
    let topModel: String?
}

struct HistoryPreparedData {
    let range: HistoryRange
    let metric: HistoryMetric
    let earliestLabel: String
    let rangeTitle: String
    let sumValue: Double
    let avgPerDay: Double
    let peakValue: Double
    let peakDate: String?
    let activeDays: Int
    let totalDays: Int
    let isExtremeSpike: Bool

    // Heatmap grid
    let columns: [[HeatmapCellInfo]]
    let monthLabels: [(Int, String)]
    let cellSize: CGFloat
    let gap: CGFloat

    // Line series (daily)
    let points: [HistoryDayPoint]
    let lineMax: Double
    let linePosMin: Double

    // Bar series (daily for short ranges, weekly for 90d / all)
    let bars: [HistoryBarBucket]
    let barsAreWeekly: Bool
    let barMax: Double
    let barPosMin: Double
}

struct ContributionHeatmapView: View {
    let heatmap: [HeatmapDay]
    let todayStr: String
    let yearSummary: YearSummary
    @ObservedObject var store: UsageStore
    var onClickDate: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredCell: HeatmapCellInfo?
    @State private var hoveredPointIdx: Int?
    @State private var hoveredBarIdx: Int?

    private var isDark: Bool { colorScheme == .dark }
    private var fgPrimary: Color { isDark ? .white : Color(white: 0.10) }
    private var fgSecondary: Color { isDark ? .white.opacity(0.68) : Color(white: 0.34) }
    private var fgMuted: Color { isDark ? .white.opacity(0.48) : Color(white: 0.48) }

    private static let monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let chartAreaHeight: CGFloat = 114.0
    private static let cardInnerWidth: CGFloat = 504.0

    private func buildData() -> HistoryPreparedData {
        let range = store.historyRange
        let metric = store.historyMetric

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        let todayDate = df.date(from: todayStr) ?? Date()

        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // Sunday = 1

        var byDate: [String: HeatmapDay] = [:]
        byDate.reserveCapacity(heatmap.count)
        for h in heatmap { byDate[h.date] = h }

        let activeDates = heatmap.filter { $0.total > 0 }.map { $0.date }.sorted()
        let maxStartBack = cal.date(byAdding: .day, value: -(52 * 7 + (cal.component(.weekday, from: todayDate) - 1)), to: todayDate) ?? todayDate
        let earliestTracked: Date = {
            if let firstStr = activeDates.first, let d = df.date(from: firstStr) {
                return max(maxStartBack, min(d, todayDate))
            }
            return cal.date(byAdding: .day, value: -83, to: todayDate) ?? todayDate
        }()

        let rangeStartRaw: Date = {
            switch range {
            case .d7:
                return cal.date(byAdding: .day, value: -6, to: todayDate) ?? todayDate
            case .d30:
                return cal.date(byAdding: .day, value: -29, to: todayDate) ?? todayDate
            case .d90:
                return cal.date(byAdding: .day, value: -89, to: todayDate) ?? todayDate
            case .month:
                let comps = cal.dateComponents([.year, .month], from: todayDate)
                return cal.date(from: comps) ?? todayDate
            case .all:
                return earliestTracked
            }
        }()
        let rangeStart = min(rangeStartRaw, todayDate)
        let totalDays = max(1, (cal.dateComponents([.day], from: rangeStart, to: todayDate).day ?? 0) + 1)

        // Build contiguous daily series & MA7 (using preceding full history so left edge has no artificial drop)
        var points: [HistoryDayPoint] = []
        points.reserveCapacity(totalDays)
        var positives: [Double] = []
        positives.reserveCapacity(totalDays)

        var sumVal: Double = 0
        var peakVal: Double = 0
        var peakDateStr: String? = nil
        var activeDaysCnt = 0
        var lineMaxVal: Double = 0
        var lineMinPos: Double = .greatestFiniteMagnitude

        for i in 0..<totalDays {
            let cur = cal.date(byAdding: .day, value: i, to: rangeStart) ?? todayDate
            let ds = df.string(from: cur)
            let dayObj = byDate[ds]
            let v = metric.value(of: dayObj)

            // 7-day trailing moving average using full dataset
            var maSum: Double = 0
            var maDenom = 0
            for back in 0..<7 {
                if let prev = cal.date(byAdding: .day, value: -back, to: cur) {
                    if prev >= earliestTracked || back == 0 {
                        let pds = df.string(from: prev)
                        maSum += metric.value(of: byDate[pds])
                        maDenom += 1
                    }
                }
            }
            let ma7 = maDenom > 0 ? (maSum / Double(maDenom)) : v

            if v > 0 {
                positives.append(v)
                activeDaysCnt += 1
                if v < lineMinPos { lineMinPos = v }
            }
            sumVal += v
            if v > peakVal {
                peakVal = v
                peakDateStr = ds
            }
            if v > lineMaxVal { lineMaxVal = v }
            if ma7 > lineMaxVal { lineMaxVal = ma7 }

            points.append(HistoryDayPoint(
                index: i,
                date: ds,
                shortDate: String(ds.dropFirst(5)),
                value: v,
                ma7: ma7,
                day: dayObj
            ))
        }

        if lineMinPos == .greatestFiniteMagnitude { lineMinPos = 0 }

        positives.sort()
        func quantile(_ arr: [Double], _ q: Double) -> Double {
            guard !arr.isEmpty else { return 0 }
            let idx = min(arr.count - 1, max(0, Int(Double(arr.count - 1) * q)))
            return arr[idx]
        }
        let p95 = quantile(positives, 0.95)
        let isExtremeSpike = (positives.count >= 12 && p95 > 0 && peakVal > p95 * 8.0)

        // Heatmap grid aligned to Sunday of rangeStart week
        let startWeekday = cal.component(.weekday, from: rangeStart)
        let gridStart = cal.date(byAdding: .day, value: -(startWeekday - 1), to: rangeStart) ?? rangeStart
        let gridSpanDays = max(0, cal.dateComponents([.day], from: gridStart, to: todayDate).day ?? 0)
        let weeks = max(1, min(53, (gridSpanDays / 7) + 1))

        let availWidth: CGFloat = 478.0
        let gap: CGFloat = weeks > 42 ? 2.0 : 2.5
        let rawCell = (availWidth - CGFloat(max(0, weeks - 1)) * gap) / CGFloat(weeks)
        // Keep 7 rows comfortably inside the 114pt shared chart area (12pt month header + 4pt + 7*cell + 6*gap <= 114)
        let maxCellForHeight: CGFloat = (96.0 - 6.0 * gap) / 7.0
        let cellSize: CGFloat = min(maxCellForHeight, max(7.4, floor(rawCell * 10.0) / 10.0))
        let pitch = cellSize + gap
        let totalGridWidth = CGFloat(weeks) * pitch - gap

        let q1 = quantile(positives, 0.25)
        let q2 = quantile(positives, 0.55)
        let q3 = quantile(positives, 0.82)

        func levelFor(_ v: Double) -> Int {
            if v <= 0 { return 0 }
            if v <= q1 { return 1 }
            if v <= q2 { return 2 }
            if v <= q3 { return 3 }
            return 4
        }

        var cols: [[HeatmapCellInfo]] = []
        var mLabels: [(Int, String)] = []
        var lastMonth = -1

        for w in 0..<weeks {
            var col: [HeatmapCellInfo] = []
            var monthForCol: Int? = nil
            for r in 0..<7 {
                let cur = cal.date(byAdding: .day, value: w * 7 + r, to: gridStart) ?? todayDate
                let ds = df.string(from: cur)
                let outOfRange = cur < rangeStart || cur > todayDate
                let m = cal.component(.month, from: cur)
                let dom = cal.component(.day, from: cur)
                if !outOfRange {
                    if dom == 1 {
                        monthForCol = m
                    } else if w == 0 && monthForCol == nil && (dom <= 22 || weeks <= 2) {
                        monthForCol = m
                    }
                }
                let dayItem = byDate[ds]
                let lv = outOfRange ? -1 : levelFor(metric.value(of: dayItem))
                col.append(HeatmapCellInfo(date: ds, isOutOfRange: outOfRange, level: lv, day: dayItem))
            }
            if let m = monthForCol, m != lastMonth {
                let xPos = CGFloat(w) * pitch
                let fitsRight = xPos + 18.0 <= max(totalGridWidth + 14.0, 40.0)
                let farFromPrev = mLabels.last.map { CGFloat(w - $0.0) * pitch >= 24.0 } ?? true
                if fitsRight && farFromPrev {
                    mLabels.append((w, Self.monthShort[m - 1]))
                    lastMonth = m
                }
            }
            cols.append(col)
        }

        // Bar chart buckets: daily for <= 35 days (7d / 30d / month), Monday-Sunday weekly for 90d / all
        let useWeeklyBars = (range == .d90 || range == .all) && totalDays > 35
        var bars: [HistoryBarBucket] = []
        var barMaxVal: Double = 0
        var barMinPos: Double = .greatestFiniteMagnitude

        if !useWeeklyBars {
            bars.reserveCapacity(points.count)
            for p in points {
                let v = p.value
                if v > barMaxVal { barMaxVal = v }
                if v > 0 && v < barMinPos { barMinPos = v }
                let topName = p.day?.top.first?.name
                bars.append(HistoryBarBucket(
                    index: p.index,
                    startDate: p.date,
                    endDate: p.date,
                    axisLabel: p.shortDate,
                    hoverRangeLabel: p.date,
                    value: v,
                    totalTokens: p.day?.total ?? 0,
                    totalCost: p.day?.cost ?? 0,
                    totalCalls: p.day?.calls ?? 0,
                    activeDays: (p.day?.total ?? 0) > 0 ? 1 : 0,
                    isWeekly: false,
                    peakDate: p.date,
                    topModel: topName
                ))
            }
        } else {
            var monCal = Calendar(identifier: .gregorian)
            monCal.firstWeekday = 2 // Monday
            struct WeekAccum {
                var startDate: String
                var endDate: String
                var value: Double = 0
                var tokens: Int64 = 0
                var cost: Double = 0
                var calls: Int = 0
                var activeDays: Int = 0
                var bestDayVal: Double = -1
                var peakDate: String
                var topModel: String? = nil
            }
            var orderKeys: [String] = []
            var buckets: [String: WeekAccum] = [:]

            for p in points {
                guard let d = df.date(from: p.date) else { continue }
                let wd = monCal.component(.weekday, from: d) // 1=Sun, 2=Mon..7=Sat
                let daysFromMon = (wd + 5) % 7
                let monDate = monCal.date(byAdding: .day, value: -daysFromMon, to: d) ?? d
                let wkKey = df.string(from: monDate)

                if buckets[wkKey] == nil {
                    orderKeys.append(wkKey)
                    buckets[wkKey] = WeekAccum(startDate: p.date, endDate: p.date, peakDate: p.date)
                }
                if var acc = buckets[wkKey] {
                    acc.endDate = p.date
                    acc.value += p.value
                    acc.tokens += p.day?.total ?? 0
                    acc.cost += p.day?.cost ?? 0
                    acc.calls += p.day?.calls ?? 0
                    if (p.day?.total ?? 0) > 0 { acc.activeDays += 1 }
                    if p.value > acc.bestDayVal {
                        acc.bestDayVal = p.value
                        acc.peakDate = p.date
                        acc.topModel = p.day?.top.first?.name
                    }
                    buckets[wkKey] = acc
                }
            }

            bars.reserveCapacity(orderKeys.count)
            for (idx, wkKey) in orderKeys.enumerated() {
                guard let acc = buckets[wkKey] else { continue }
                if acc.value > barMaxVal { barMaxVal = acc.value }
                if acc.value > 0 && acc.value < barMinPos { barMinPos = acc.value }
                let sShort = String(acc.startDate.dropFirst(5))
                let eShort = String(acc.endDate.dropFirst(5))
                let hoverLbl = sShort == eShort ? acc.startDate : "\(sShort) ~ \(eShort)"
                bars.append(HistoryBarBucket(
                    index: idx,
                    startDate: acc.startDate,
                    endDate: acc.endDate,
                    axisLabel: sShort,
                    hoverRangeLabel: hoverLbl,
                    value: acc.value,
                    totalTokens: acc.tokens,
                    totalCost: acc.cost,
                    totalCalls: acc.calls,
                    activeDays: acc.activeDays,
                    isWeekly: true,
                    peakDate: acc.peakDate,
                    topModel: acc.topModel
                ))
            }
        }
        if barMinPos == .greatestFiniteMagnitude { barMinPos = 0 }

        let earliestStr = df.string(from: rangeStart)
        let earliestLabel = earliestStr.prefix(4) == todayStr.prefix(4)
            ? String(earliestStr.dropFirst(5))
            : earliestStr
        let rangeTitle = range == .all ? "\(earliestLabel)起" : range.summaryPrefix

        return HistoryPreparedData(
            range: range,
            metric: metric,
            earliestLabel: earliestLabel,
            rangeTitle: rangeTitle,
            sumValue: sumVal,
            avgPerDay: sumVal / Double(totalDays),
            peakValue: peakVal,
            peakDate: peakDateStr,
            activeDays: activeDaysCnt,
            totalDays: totalDays,
            isExtremeSpike: isExtremeSpike,
            columns: cols,
            monthLabels: mLabels,
            cellSize: cellSize,
            gap: gap,
            points: points,
            lineMax: lineMaxVal,
            linePosMin: lineMinPos,
            bars: bars,
            barsAreWeekly: useWeeklyBars,
            barMax: barMaxVal,
            barPosMin: barMinPos
        )
    }

    private func effectiveLogScale(for data: HistoryPreparedData) -> Bool {
        switch store.historyScale {
        case .log: return true
        case .linear: return false
        case .auto: return data.isExtremeSpike
        }
    }

    private func logBase(maxVal: Double, minPos: Double) -> Double {
        guard maxVal > 0 else { return 1.0 }
        let floorCandidate = minPos > 0 ? (minPos * 0.4) : (maxVal / 500.0)
        return min(maxVal / 12.0, max(maxVal / 3000.0, floorCandidate))
    }

    private func normY(value: Double, maxVal: Double, minPos: Double, isLog: Bool) -> CGFloat {
        guard maxVal > 0, value > 0 else { return 0 }
        if !isLog {
            return CGFloat(min(1.0, max(0.0, value / maxVal)))
        }
        let base = logBase(maxVal: maxVal, minPos: minPos)
        let denom = log10(1.0 + maxVal / base)
        guard denom > 0 else { return 0 }
        return CGFloat(min(1.0, max(0.0, log10(1.0 + value / base) / denom)))
    }

    private func midTickValue(maxVal: Double, minPos: Double, isLog: Bool) -> Double {
        guard maxVal > 0 else { return 0 }
        if !isLog { return maxVal * 0.5 }
        let base = logBase(maxVal: maxVal, minPos: minPos)
        return base * (pow(1.0 + maxVal / base, 0.5) - 1.0)
    }

    private func cellFill(_ lv: Int, metric: HistoryMetric) -> Color {
        if lv <= 0 {
            return isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
        }
        switch metric {
        case .tokens:
            switch lv {
            case 1: return Color(red: 0.055, green: 0.267, blue: 0.161)
            case 2: return Color(red: 0.000, green: 0.427, blue: 0.196)
            case 3: return Color(red: 0.149, green: 0.651, blue: 0.255)
            default: return Color(red: 0.224, green: 0.827, blue: 0.325)
            }
        case .cost:
            switch lv {
            case 1: return Color(red: 0.320, green: 0.210, blue: 0.060)
            case 2: return Color(red: 0.540, green: 0.340, blue: 0.070)
            case 3: return Color(red: 0.790, green: 0.520, blue: 0.110)
            default: return Color(red: 0.980, green: 0.710, blue: 0.220)
            }
        case .calls:
            switch lv {
            case 1: return Color(red: 0.080, green: 0.220, blue: 0.360)
            case 2: return Color(red: 0.110, green: 0.370, blue: 0.600)
            case 3: return Color(red: 0.210, green: 0.560, blue: 0.850)
            default: return Color(red: 0.380, green: 0.750, blue: 0.990)
            }
        }
    }

    private var ma7Color: Color {
        store.historyMetric == .cost
            ? Color(red: 0.42, green: 0.78, blue: 1.0)
            : Color(red: 0.99, green: 0.74, blue: 0.26)
    }

    var body: some View {
        let data = buildData()
        let isLog = effectiveLogScale(for: data)

        VStack(alignment: .leading, spacing: 6) {
            // Row 1: Title + View Switcher + Date Range Selector
            HStack(spacing: 6) {
                Text("历史活跃")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(fgPrimary)

                Spacer(minLength: 4)

                // View mode 3-way pill (Heatmap / Line / Bar)
                HStack(spacing: 1) {
                    ForEach(HistoryViewMode.allCases) { mode in
                        let active = store.historyView == mode
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                store.historyView = mode
                                hoveredCell = nil
                                hoveredPointIdx = nil
                                hoveredBarIdx = nil
                            }
                        } label: {
                            Image(systemName: mode.symbol)
                                .font(.system(size: 10, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? fgPrimary : fgSecondary)
                                .frame(width: 22, height: 18)
                                .background {
                                    if active {
                                        SpecularPillBackground(highlighted: true)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help("切换至\(mode.label)")
                    }
                }
                .padding(2)
                .background(SpecularPillBackground(highlighted: false))

                // Date range 5-way segmented pill
                HStack(spacing: 1) {
                    ForEach(HistoryRange.allCases) { r in
                        let active = store.historyRange == r
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                store.historyRange = r
                                hoveredCell = nil
                                hoveredPointIdx = nil
                                hoveredBarIdx = nil
                            }
                        } label: {
                            Text(r.label)
                                .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? fgPrimary : fgSecondary)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background {
                                    if active {
                                        SpecularPillBackground(highlighted: true)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(SpecularPillBackground(highlighted: false))
            }

            // Row 2: Range summary / live hover inspection bar
            summaryReadoutBar(data: data)
                .frame(height: 15)

            // Row 3: Shared fixed-height chart area (zero popover jump across views)
            Group {
                switch store.historyView {
                case .heatmap:
                    heatmapBody(data: data)
                case .line:
                    lineChartBody(data: data, isLog: isLog)
                case .bar:
                    barChartBody(data: data, isLog: isLog)
                }
            }
            .frame(width: Self.cardInnerWidth, height: Self.chartAreaHeight, alignment: .topLeading)

            // Row 4: Footer — Metric switcher left, view-specific legend/controls right
            footerControlBar(data: data, isLog: isLog)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDark ? Color.black.opacity(0.24) : Color.white.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.28 : 0.75),
                            Color.white.opacity(isDark ? 0.06 : 0.20),
                            Color.white.opacity(isDark ? 0.16 : 0.45),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
        )
    }

    // MARK: Row 2 — Summary & Hover Readout

    @ViewBuilder
    private func summaryReadoutBar(data: HistoryPreparedData) -> some View {
        let accent = data.metric.accent

        HStack(spacing: 6) {
            if store.historyView == .heatmap, let h = hoveredCell, !h.isOutOfRange {
                dayHoverReadout(date: h.date, day: h.day, ma7: nil, metric: data.metric)
            } else if store.historyView == .line,
                      let idx = hoveredPointIdx, idx >= 0 && idx < data.points.count
            {
                let p = data.points[idx]
                dayHoverReadout(
                    date: p.date,
                    day: p.day,
                    ma7: store.historyShowMA7 ? p.ma7 : nil,
                    metric: data.metric
                )
            } else if store.historyView == .bar,
                      let idx = hoveredBarIdx, idx >= 0 && idx < data.bars.count
            {
                let b = data.bars[idx]
                if b.isWeekly {
                    HStack(spacing: 6) {
                        Text(b.hoverRangeLabel)
                            .foregroundStyle(fgSecondary)
                        Text(data.metric.format(b.value))
                            .fontWeight(.semibold)
                            .foregroundStyle(accent)
                        if data.metric != .tokens {
                            Text("· \(Fmt.tokens(b.totalTokens))")
                                .foregroundStyle(fgSecondary)
                        }
                        if data.metric != .cost {
                            Text("· \(Fmt.cost(b.totalCost))")
                                .foregroundStyle(fgSecondary)
                        }
                        Spacer(minLength: 4)
                        Text("活跃 \(b.activeDays) 天")
                            .foregroundStyle(fgMuted)
                    }
                    .font(.system(size: 10, design: .monospaced))
                } else {
                    let pt = idx < data.points.count ? data.points[idx].day : nil
                    dayHoverReadout(date: b.startDate, day: pt, ma7: nil, metric: data.metric)
                }
            } else {
                // Default range summary
                HStack(spacing: 6) {
                    Text(data.rangeTitle)
                        .foregroundStyle(fgSecondary)
                    Text(data.metric.format(data.sumValue))
                        .fontWeight(.semibold)
                        .foregroundStyle(accent)
                    Text("· 日均 \(data.metric.format(data.avgPerDay))")
                        .foregroundStyle(fgSecondary)
                    if store.historyView == .bar && data.barsAreWeekly {
                        if data.barMax > 0 {
                            Text("· 周峰 \(data.metric.format(data.barMax))")
                                .foregroundStyle(fgMuted)
                        }
                    } else if data.peakValue > 0 {
                        Text("· 峰值 \(data.metric.format(data.peakValue))")
                            .foregroundStyle(fgMuted)
                    }
                    Spacer(minLength: 4)
                    Text("活跃 \(data.activeDays)天")
                        .foregroundStyle(fgSecondary)
                    if data.range == .all {
                        Text("连续 \(yearSummary.streak)天")
                            .foregroundStyle(Color(red: 0.224, green: 0.827, blue: 0.325))
                    }
                }
                .font(.system(size: 10, design: .monospaced))
            }
        }
    }

    @ViewBuilder
    private func dayHoverReadout(date: String, day: HeatmapDay?, ma7: Double?, metric: HistoryMetric) -> some View {
        if let d = day, d.total > 0 {
            HStack(spacing: 5) {
                Text(date)
                    .foregroundStyle(fgSecondary)
                Text(metric.format(metric.value(of: d)))
                    .fontWeight(.semibold)
                    .foregroundStyle(metric.accent)
                if metric != .tokens {
                    Text("· \(Fmt.tokens(d.total))")
                        .foregroundStyle(fgSecondary)
                }
                if metric != .cost {
                    Text("· \(Fmt.cost(d.cost))")
                        .foregroundStyle(fgSecondary)
                }
                if let ma7 {
                    Text("· MA7 \(metric.format(ma7))")
                        .foregroundStyle(ma7Color)
                } else if let top = d.top.first {
                    Text("· \(top.name == "unknown" ? "其他" : top.name)")
                        .foregroundStyle(fgMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, design: .monospaced))
        } else {
            HStack(spacing: 5) {
                Text("\(date) · 无调用记录")
                    .foregroundStyle(fgSecondary)
                if let ma7, ma7 > 0 {
                    Text("· MA7 \(metric.format(ma7))")
                        .foregroundStyle(ma7Color)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, design: .monospaced))
        }
    }

    // MARK: View 1 — Heatmap

    @ViewBuilder
    private func heatmapBody(data: HistoryPreparedData) -> some View {
        let cellSize = data.cellSize
        let gap = data.gap
        let pitch = cellSize + gap
        let corner = max(1.8, cellSize * 0.24)
        let gridW = max(cellSize, CGFloat(data.columns.count) * pitch - gap)
        let gridH = 7 * pitch - gap

        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .leading) {
                Color.clear.frame(height: 12)
                ForEach(data.monthLabels, id: \.0) { colIdx, label in
                    Text(label)
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(fgSecondary)
                        .offset(x: 26 + CGFloat(colIdx) * pitch)
                }
            }
            .frame(height: 12)

            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: pitch)
                    Text("Mon").frame(height: pitch, alignment: .leading)
                    Color.clear.frame(height: pitch)
                    Text("Wed").frame(height: pitch, alignment: .leading)
                    Color.clear.frame(height: pitch)
                    Text("Fri").frame(height: pitch, alignment: .leading)
                    Color.clear.frame(height: cellSize)
                }
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(fgSecondary)
                .frame(width: 22, alignment: .leading)

                Canvas { ctx, _ in
                    for (w, col) in data.columns.enumerated() {
                        for (r, cell) in col.enumerated() {
                            if cell.isOutOfRange { continue }
                            let x = CGFloat(w) * pitch
                            let y = CGFloat(r) * pitch
                            let rect = CGRect(x: x, y: y, width: cellSize, height: cellSize)
                            let path = Path(roundedRect: rect, cornerRadius: corner)
                            ctx.fill(path, with: .color(cellFill(cell.level, metric: data.metric)))

                            if hoveredCell?.date == cell.date {
                                ctx.stroke(path, with: .color(fgPrimary), lineWidth: 1.1)
                            } else if cell.level == 0 {
                                ctx.stroke(path, with: .color(isDark ? .white.opacity(0.08) : .black.opacity(0.06)), lineWidth: 0.5)
                            }
                        }
                    }
                }
                .frame(width: gridW, height: gridH)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        let w = Int(loc.x / pitch)
                        let r = Int(loc.y / pitch)
                        if w >= 0 && w < data.columns.count && r >= 0 && r < 7 {
                            let c = data.columns[w][r]
                            hoveredCell = c.isOutOfRange ? nil : c
                        } else {
                            hoveredCell = nil
                        }
                    case .ended:
                        hoveredCell = nil
                    }
                }
                .onTapGesture {
                    if let h = hoveredCell, let d = h.day, d.total > 0 {
                        onClickDate?(h.date)
                    }
                }

                // When short-range heatmap leaves ample space on the right, surface compact range highlights
                if data.columns.count <= 12 {
                    Spacer(minLength: 14)
                    shortHeatmapHighlights(data: data)
                        .frame(maxWidth: 260, maxHeight: gridH, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func shortHeatmapHighlights(data: HistoryPreparedData) -> some View {
        let activeRate = data.totalDays > 0 ? Int(round(Double(data.activeDays) / Double(data.totalDays) * 100)) : 0
        let peakDayStr = data.peakDate.map { String($0.dropFirst(5)) } ?? "—"
        let topModel: String = {
            var agg: [String: Int64] = [:]
            for p in data.points {
                if let tops = p.day?.top {
                    for tp in tops {
                        agg[tp.name, default: 0] += tp.total
                    }
                }
            }
            if let best = agg.max(by: { $0.value < $1.value }) {
                return best.key == "unknown" ? "其他" : best.key
            }
            return "—"
        }()

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("峰值单日")
                    .font(.system(size: 9.5))
                    .foregroundStyle(fgMuted)
                    .frame(width: 46, alignment: .leading)
                Text(peakDayStr)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(fgSecondary)
                Text(data.metric.format(data.peakValue))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(data.metric.accent)
            }
            HStack(spacing: 6) {
                Text("活跃占比")
                    .font(.system(size: 9.5))
                    .foregroundStyle(fgMuted)
                    .frame(width: 46, alignment: .leading)
                Text("\(data.activeDays)/\(data.totalDays) 天")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(fgPrimary.opacity(0.9))
                Text("(\(activeRate)%)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(fgSecondary)
            }
            HStack(spacing: 6) {
                Text("主力模型")
                    .font(.system(size: 9.5))
                    .foregroundStyle(fgMuted)
                    .frame(width: 46, alignment: .leading)
                Text(topModel)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(fgPrimary.opacity(0.9))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07), lineWidth: 0.6)
        )
    }

    // MARK: View 2 — Line + Area + MA7 Chart

    private func lineChartBody(data: HistoryPreparedData, isLog: Bool) -> some View {
        let yAxisW: CGFloat = 43
        let plotW: CGFloat = Self.cardInnerWidth - yAxisW - 6
        let topPad: CGFloat = 6
        let plotH: CGFloat = 88
        let maxVal = max(data.lineMax, 0)
        let midVal = midTickValue(maxVal: maxVal, minPos: data.linePosMin, isLog: isLog)
        let accent = data.metric.accent
        let pts = data.points
        let showDots = pts.count <= 31

        func xFor(_ i: Int) -> CGFloat {
            guard pts.count > 1 else { return plotW * 0.5 }
            return CGFloat(i) / CGFloat(pts.count - 1) * plotW
        }
        func yFor(_ v: Double) -> CGFloat {
            let n = normY(value: v, maxVal: maxVal, minPos: data.linePosMin, isLog: isLog)
            return topPad + (1.0 - n) * plotH
        }

        let xTicks = pickXAxisIndices(count: pts.count, targetTicks: pts.count <= 7 ? pts.count : 5)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                // Y-axis ticks
                VStack(alignment: .trailing, spacing: 0) {
                    Text(data.metric.formatAxis(maxVal))
                        .frame(height: 12, alignment: .topTrailing)
                    Spacer()
                    Text(data.metric.formatAxis(midVal))
                        .frame(height: 12, alignment: .trailing)
                    Spacer()
                    Text(data.metric.formatAxis(0))
                        .frame(height: 12, alignment: .bottomTrailing)
                }
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(fgMuted)
                .frame(width: yAxisW, height: topPad + plotH, alignment: .trailing)

                // Plot canvas
                Canvas { ctx, size in
                    let gridColor = isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
                    for frac in [CGFloat(0.0), 0.5, 1.0] {
                        let gy = topPad + frac * plotH
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: gy))
                        line.addLine(to: CGPoint(x: size.width, y: gy))
                        ctx.stroke(
                            line,
                            with: .color(gridColor),
                            style: StrokeStyle(lineWidth: 0.6, dash: frac == 1.0 ? [] : [2.5, 2.5])
                        )
                    }

                    guard !pts.isEmpty, maxVal > 0 else { return }

                    // Area fill under primary line
                    if pts.count > 1 {
                        var area = Path()
                        area.move(to: CGPoint(x: xFor(0), y: topPad + plotH))
                        for p in pts {
                            area.addLine(to: CGPoint(x: xFor(p.index), y: yFor(p.value)))
                        }
                        area.addLine(to: CGPoint(x: xFor(pts.count - 1), y: topPad + plotH))
                        area.closeSubpath()
                        ctx.fill(
                            area,
                            with: .linearGradient(
                                Gradient(colors: [accent.opacity(isDark ? 0.30 : 0.24), accent.opacity(0.01)]),
                                startPoint: CGPoint(x: 0, y: topPad),
                                endPoint: CGPoint(x: 0, y: topPad + plotH)
                            )
                        )
                    }

                    // Primary line
                    var mainPath = Path()
                    for (idx, p) in pts.enumerated() {
                        let pt = CGPoint(x: xFor(p.index), y: yFor(p.value))
                        if idx == 0 { mainPath.move(to: pt) } else { mainPath.addLine(to: pt) }
                    }
                    ctx.stroke(
                        mainPath,
                        with: .color(accent),
                        style: StrokeStyle(lineWidth: pts.count > 120 ? 1.25 : 1.65, lineCap: .round, lineJoin: .round)
                    )

                    // Optional 7-day moving average dashed overlay
                    if store.historyShowMA7 && pts.count > 1 {
                        var maPath = Path()
                        for (idx, p) in pts.enumerated() {
                            let pt = CGPoint(x: xFor(p.index), y: yFor(p.ma7))
                            if idx == 0 { maPath.move(to: pt) } else { maPath.addLine(to: pt) }
                        }
                        ctx.stroke(
                            maPath,
                            with: .color(ma7Color.opacity(0.88)),
                            style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round, dash: [3.5, 2.5])
                        )
                    }

                    // Subtle data dots for short ranges (<= 31 days)
                    if showDots {
                        let r: CGFloat = pts.count <= 10 ? 2.6 : 1.7
                        for p in pts where p.value > 0 {
                            let pt = CGPoint(x: xFor(p.index), y: yFor(p.value))
                            let dot = Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                            ctx.fill(dot, with: .color(accent))
                        }
                    }

                    // Hover crosshair + highlight rings
                    if let hi = hoveredPointIdx, hi >= 0 && hi < pts.count {
                        let p = pts[hi]
                        let hx = xFor(hi)
                        let hy = yFor(p.value)

                        var vline = Path()
                        vline.move(to: CGPoint(x: hx, y: topPad))
                        vline.addLine(to: CGPoint(x: hx, y: topPad + plotH))
                        ctx.stroke(
                            vline,
                            with: .color(fgPrimary.opacity(0.35)),
                            style: StrokeStyle(lineWidth: 0.8, dash: [2, 2])
                        )

                        if store.historyShowMA7 {
                            let my = yFor(p.ma7)
                            let mDot = Path(ellipseIn: CGRect(x: hx - 2.6, y: my - 2.6, width: 5.2, height: 5.2))
                            ctx.fill(mDot, with: .color(ma7Color))
                        }

                        let glow = Path(ellipseIn: CGRect(x: hx - 5.5, y: hy - 5.5, width: 11, height: 11))
                        ctx.fill(glow, with: .color(accent.opacity(0.28)))
                        let dot = Path(ellipseIn: CGRect(x: hx - 3.2, y: hy - 3.2, width: 6.4, height: 6.4))
                        ctx.fill(dot, with: .color(accent))
                        ctx.stroke(dot, with: .color(fgPrimary), lineWidth: 1.1)
                    }
                }
                .frame(width: plotW, height: topPad + plotH)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        guard !pts.isEmpty else { hoveredPointIdx = nil; return }
                        if pts.count == 1 {
                            hoveredPointIdx = 0
                        } else {
                            let raw = Int(round((loc.x / max(1, plotW)) * CGFloat(pts.count - 1)))
                            hoveredPointIdx = min(pts.count - 1, max(0, raw))
                        }
                    case .ended:
                        hoveredPointIdx = nil
                    }
                }
                .onTapGesture {
                    if let hi = hoveredPointIdx, hi >= 0 && hi < pts.count,
                       let d = pts[hi].day, d.total > 0
                    {
                        onClickDate?(pts[hi].date)
                    }
                }
            }

            // X-axis date labels
            ZStack(alignment: .leading) {
                Color.clear.frame(height: 13)
                ForEach(xTicks, id: \.self) { idx in
                    if idx < pts.count {
                        let frac = pts.count > 1 ? CGFloat(idx) / CGFloat(pts.count - 1) : 0.5
                        let rawX = yAxisW + 6 + frac * plotW
                        let clampedX = min(Self.cardInnerWidth - 28, max(yAxisW + 6, rawX - 14))
                        Text(pts[idx].shortDate)
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(fgMuted)
                            .offset(x: clampedX)
                    }
                }
            }
            .frame(height: 13)
        }
    }

    // MARK: View 3 — Bar Chart (Daily for short ranges, Weekly aggregated for 90d / All)

    @ViewBuilder
    private func barChartBody(data: HistoryPreparedData, isLog: Bool) -> some View {
        let yAxisW: CGFloat = 43
        let plotW: CGFloat = Self.cardInnerWidth - yAxisW - 6
        let topPad: CGFloat = 6
        let plotH: CGFloat = 88
        let bars = data.bars
        let maxVal = max(data.barMax, 0)
        let midVal = midTickValue(maxVal: maxVal, minPos: data.barPosMin, isLog: isLog)
        let accent = data.metric.accent

        let n = max(1, bars.count)
        let slotW = plotW / CGFloat(n)
        let barGap: CGFloat = n <= 10 ? 8.0 : (n <= 20 ? 4.0 : (n <= 40 ? 2.5 : 1.5))
        let barW = min(38.0, max(3.0, slotW - barGap))
        let xTicks = pickXAxisIndices(count: bars.count, targetTicks: bars.count <= 7 ? bars.count : 5)

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                // Y-axis ticks
                VStack(alignment: .trailing, spacing: 0) {
                    Text(data.metric.formatAxis(maxVal))
                        .frame(height: 12, alignment: .topTrailing)
                    Spacer()
                    Text(data.metric.formatAxis(midVal))
                        .frame(height: 12, alignment: .trailing)
                    Spacer()
                    Text(data.metric.formatAxis(0))
                        .frame(height: 12, alignment: .bottomTrailing)
                }
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(fgMuted)
                .frame(width: yAxisW, height: topPad + plotH, alignment: .trailing)

                // Bars canvas
                Canvas { ctx, size in
                    let gridColor = isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
                    for frac in [CGFloat(0.0), 0.5, 1.0] {
                        let gy = topPad + frac * plotH
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: gy))
                        line.addLine(to: CGPoint(x: size.width, y: gy))
                        ctx.stroke(
                            line,
                            with: .color(gridColor),
                            style: StrokeStyle(lineWidth: 0.6, dash: frac == 1.0 ? [] : [2.5, 2.5])
                        )
                    }

                    guard !bars.isEmpty, maxVal > 0 else { return }

                    for b in bars {
                        let cx = (CGFloat(b.index) + 0.5) * slotW
                        let norm = normY(value: b.value, maxVal: maxVal, minPos: data.barPosMin, isLog: isLog)
                        let h = b.value > 0 ? max(2.0, norm * plotH) : 0
                        let rect = CGRect(x: cx - barW * 0.5, y: topPad + plotH - h, width: barW, height: h)
                        let corner = min(3.5, barW * 0.35)
                        let path = Path(roundedRect: rect, cornerRadius: corner)

                        let isHovered = hoveredBarIdx == b.index
                        let dimFactor: Double = (hoveredBarIdx != nil && !isHovered) ? 0.52 : 1.0

                        if h > 0 {
                            ctx.fill(
                                path,
                                with: .linearGradient(
                                    Gradient(colors: [
                                        accent.opacity(0.95 * dimFactor),
                                        accent.opacity(0.55 * dimFactor),
                                    ]),
                                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                                )
                            )
                            if isHovered {
                                ctx.stroke(path, with: .color(fgPrimary.opacity(0.92)), lineWidth: 1.0)
                            }
                        } else if isHovered {
                            let stub = CGRect(x: cx - barW * 0.5, y: topPad + plotH - 2, width: barW, height: 2)
                            ctx.fill(Path(stub), with: .color(fgMuted.opacity(0.6)))
                        }
                    }
                }
                .frame(width: plotW, height: topPad + plotH)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        guard !bars.isEmpty else { hoveredBarIdx = nil; return }
                        let idx = Int(floor(loc.x / max(1, slotW)))
                        hoveredBarIdx = (idx >= 0 && idx < bars.count) ? idx : nil
                    case .ended:
                        hoveredBarIdx = nil
                    }
                }
                .onTapGesture {
                    if let hi = hoveredBarIdx, hi >= 0 && hi < bars.count, bars[hi].totalTokens > 0 {
                        onClickDate?(bars[hi].peakDate)
                    }
                }
            }

            // X-axis labels
            ZStack(alignment: .leading) {
                Color.clear.frame(height: 13)
                ForEach(xTicks, id: \.self) { idx in
                    if idx < bars.count {
                        let cx = yAxisW + 6 + (CGFloat(idx) + 0.5) * slotW
                        let clampedX = min(Self.cardInnerWidth - 28, max(yAxisW + 6, cx - 14))
                        Text(bars[idx].axisLabel)
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(fgMuted)
                            .offset(x: clampedX)
                    }
                }
            }
            .frame(height: 13)
        }
    }

    private func pickXAxisIndices(count: Int, targetTicks: Int) -> [Int] {
        guard count > 0 else { return [] }
        if count <= targetTicks { return Array(0..<count) }
        var out: [Int] = []
        let steps = max(1, targetTicks - 1)
        for s in 0...steps {
            let idx = Int(round(Double(s) / Double(steps) * Double(count - 1)))
            if out.last != idx { out.append(idx) }
        }
        return out
    }

    // MARK: Row 4 — Footer Controls (Metric Switcher + View Legend / Scale / MA7)

    @ViewBuilder
    private func footerControlBar(data: HistoryPreparedData, isLog: Bool) -> some View {
        HStack(spacing: 6) {
            // Metric switcher (Token / 花费 / 次数)
            HStack(spacing: 1) {
                ForEach(HistoryMetric.allCases) { m in
                    let active = store.historyMetric == m
                    Button {
                        withAnimation(.snappy(duration: 0.15)) {
                            store.historyMetric = m
                        }
                    } label: {
                        Text(m.label)
                            .font(.system(size: 9, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? m.accent : fgSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background {
                                if active {
                                    SpecularPillBackground(highlighted: true)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(1.5)
            .background(SpecularPillBackground(highlighted: false))

            if store.historyView == .bar && data.barsAreWeekly {
                Text("按周汇总")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(fgMuted)
            } else if store.historyView == .heatmap {
                Text("点击打开大屏明细")
                    .font(.system(size: 9))
                    .foregroundStyle(fgMuted)
            }

            Spacer(minLength: 4)

            if store.historyView == .heatmap {
                HStack(spacing: 3) {
                    Text("Less")
                        .font(.system(size: 9))
                        .foregroundStyle(fgSecondary)
                    ForEach(0..<5, id: \.self) { lv in
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(cellFill(lv, metric: data.metric))
                            .frame(width: 8, height: 8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 1.8)
                                    .stroke((isDark ? Color.white : Color.black).opacity(lv == 0 ? 0.12 : 0.08), lineWidth: 0.5)
                            )
                    }
                    Text("More")
                        .font(.system(size: 9))
                        .foregroundStyle(fgSecondary)
                }
            } else {
                // MA7 toggle (for Line view)
                if store.historyView == .line {
                    Button {
                        withAnimation(.snappy(duration: 0.15)) {
                            store.historyShowMA7.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            HStack(spacing: 2) {
                                Rectangle()
                                    .fill(store.historyShowMA7 ? ma7Color : fgMuted)
                                    .frame(width: 4, height: 1.5)
                                Rectangle()
                                    .fill(store.historyShowMA7 ? ma7Color : fgMuted)
                                    .frame(width: 4, height: 1.5)
                            }
                            Text("MA7")
                                .font(.system(size: 9, weight: store.historyShowMA7 ? .semibold : .medium, design: .monospaced))
                                .foregroundStyle(store.historyShowMA7 ? ma7Color : fgMuted)
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(SpecularPillBackground(highlighted: store.historyShowMA7))
                    }
                    .buttonStyle(.plain)
                    .help("显示或隐藏 7 日移动平均线")
                }

                // Linear / Log Y-axis scale toggle (auto-log on extreme spikes, click to override)
                Button {
                    withAnimation(.snappy(duration: 0.15)) {
                        store.historyScale = isLog ? .linear : .log
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(isLog ? (store.historyScale == .auto ? "对数·自动" : "对数") : "线性")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(isLog ? data.metric.accent : fgSecondary)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(SpecularPillBackground(highlighted: isLog))
                }
                .buttonStyle(.plain)
                .help("切换纵轴刻度：线性 / 对数（存在极端尖峰时默认对数防压平曲线）")
            }
        }
    }
}

// MARK: - Main Liquid Glass Popover View

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isDark ? Color.black.opacity(0.22) : Color.white.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.28 : 0.75),
                                Color.white.opacity(isDark ? 0.06 : 0.20),
                                Color.white.opacity(isDark ? 0.16 : 0.45),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            )
    }
}

struct SpecularPillBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var highlighted: Bool = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        Capsule()
            .fill(
                highlighted
                    ? (isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.85))
                    : (isDark ? Color.black.opacity(0.24) : Color.white.opacity(0.45))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? (highlighted ? 0.40 : 0.24) : 0.85),
                                Color.white.opacity(isDark ? 0.08 : 0.25),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.7
                    )
            )
    }
}

struct CodeBurnPopoverView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var editingWbBudget: Bool = false
    var onClose: () -> Void

    private var isDark: Bool { colorScheme == .dark }
    private var fgPrimary: Color { isDark ? .white : Color(white: 0.10) }
    private var fgSecondary: Color { isDark ? .white.opacity(0.68) : Color(white: 0.34) }
    private var fgMuted: Color { isDark ? .white.opacity(0.48) : Color(white: 0.48) }
    private var costGreen: Color { isDark ? Color(red: 0.20, green: 0.85, blue: 0.62) : Color(red: 0.02, green: 0.58, blue: 0.38) }

    private let periodTabs: [(String, String)] = [
        ("today", "今日"),
        ("7d", "7天"),
        ("month", "本月"),
        ("all", "全部"),
    ]

    var body: some View {
        VStack(spacing: 10) {
            headerBar

            if let p = store.payload, let cur = p.periods[store.selectedPeriod] {
                heroCard(payload: p, block: cur)
                if let quotas = p.quotas, !quotas.isEmpty {
                    quotasCard(quotas: quotas)
                }
                modelsCard(block: cur)
                ContributionHeatmapView(
                    heatmap: p.heatmap,
                    todayStr: p.today,
                    yearSummary: p.year_summary,
                    store: store,
                    onClickDate: { ds in
                        onClose()
                        store.openWebDashboard(date: ds)
                    }
                )
                footerBar(payload: p)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在读取本地 AI 用量缓存…")
                        .font(.system(size: 12))
                        .foregroundStyle(fgSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(14)
        .frame(width: 556)
    }

    // 1. Top Liquid Glass Navigation Bar
    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.78, blue: 0.30), Color(red: 0.98, green: 0.45, blue: 0.14)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Text("CodeBurn")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(fgPrimary)
                Circle()
                    .fill(Color(red: 0.224, green: 0.827, blue: 0.325))
                    .frame(width: 6, height: 6)
                    .help("100% 本地离线")
            }

            Spacer()

            // Period segmented glass pills
            HStack(spacing: 2) {
                ForEach(periodTabs, id: \.0) { key, label in
                    let active = store.selectedPeriod == key
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            store.selectedPeriod = key
                        }
                    } label: {
                        Text(label)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? fgPrimary : fgSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4)
                            .background {
                                if active {
                                    SpecularPillBackground(highlighted: true)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(SpecularPillBackground(highlighted: false))

            Spacer()

            // Quick icon buttons
            HStack(spacing: 5) {
                glassIconButton(
                    symbol: store.clearGlass ? "drop.fill" : "drop",
                    help: store.clearGlass ? "切换为标准液态玻璃" : "切换为通透液态玻璃"
                ) {
                    store.toggleGlassStyle()
                }
                glassIconButton(
                    symbol: "arrow.clockwise",
                    help: "立即增量刷新",
                    spinning: store.isRefreshing
                ) {
                    store.refresh(rebuild: false)
                }
                glassIconButton(
                    symbol: "macwindow",
                    help: "打开完整 Web 看板"
                ) {
                    onClose()
                    store.openWebDashboard()
                }
            }
        }
    }

    private func glassIconButton(symbol: String, help: String, spinning: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(fgPrimary.opacity(0.92))
                .frame(width: 27, height: 24)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.7).repeatForever(autoreverses: false) : .default, value: spinning)
                .background(SpecularPillBackground(highlighted: false))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // 2. Hero Summary Card
    private func heroCard(payload: MenubarPayload, block: PeriodBlock) -> some View {
        let tot = block.total
        let periodTitle: String = {
            switch store.selectedPeriod {
            case "today": return "今日 (\(payload.today.dropFirst(5)))"
            case "7d": return "近 7 天汇总"
            case "month": return "本月 (\(payload.month))"
            default: return "全部本地历史"
            }
        }()

        return GlassCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Text(periodTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(fgSecondary)

                    Spacer()

                    if let hit = tot.hit {
                        Text(String(format: "缓存命中 %.0f%%", hit * 100))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.25, green: 0.78, blue: 0.99))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.18)))
                    }

                    Text("\(Fmt.calls(tot.calls)) 次")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(fgSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.07)))
                }

                // Big KPI Row
                HStack(alignment: .lastTextBaseline) {
                    Text(Fmt.tokens(tot.total))
                        .font(.system(size: 28, weight: .bold, design: .monospaced))
                        .foregroundStyle(fgPrimary)
                    Text(Fmt.tokensCN(tot.total))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(fgSecondary)
                        .padding(.leading, 2)
                    Spacer()
                    Text(tot.priced_tokens > 0 ? Fmt.cost(tot.cost) : "—")
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundStyle(costGreen)
                }

                // 4-Segment Token Composition Bar
                tokenMixBar(tot)

                HStack(spacing: 12) {
                    mixLegendItem("新增", tot.uncached_input, Color(red: 0.38, green: 0.65, blue: 0.98))
                    mixLegendItem("缓写", tot.cache_write, Color(red: 0.96, green: 0.62, blue: 0.04))
                    mixLegendItem("缓读", tot.cache_read, Color(red: 0.13, green: 0.83, blue: 0.93))
                    mixLegendItem("输出", tot.output, Color(red: 0.75, green: 0.52, blue: 0.99))
                    Spacer()
                    HStack(spacing: 6) {
                        ForEach(block.tools.prefix(3)) { t in
                            HStack(spacing: 3) {
                                Circle().fill(Fmt.toolColor(t.short)).frame(width: 5, height: 5)
                                Text("\(t.short) \(Fmt.tokens(t.total))")
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(fgSecondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func tokenMixBar(_ tot: BucketStats) -> some View {
        let all = max(1.0, Double(tot.total))
        let segs: [(Double, Color)] = [
            (Double(tot.uncached_input) / all, Color(red: 0.38, green: 0.65, blue: 0.98)),
            (Double(tot.cache_write) / all, Color(red: 0.96, green: 0.62, blue: 0.04)),
            (Double(tot.cache_read) / all, Color(red: 0.13, green: 0.83, blue: 0.93)),
            (Double(tot.output) / all, Color(red: 0.75, green: 0.52, blue: 0.99)),
        ].filter { $0.0 > 0 }

        return GeometryReader { geo in
            let w = geo.size.width
            HStack(spacing: 2) {
                if segs.isEmpty {
                    Capsule().fill(isDark ? Color.white.opacity(0.1) : Color.black.opacity(0.08))
                } else {
                    ForEach(Array(segs.enumerated()), id: \.offset) { _, seg in
                        Capsule()
                            .fill(seg.1)
                            .frame(width: max(6, (w - CGFloat(segs.count - 1) * 2) * seg.0))
                    }
                }
            }
        }
        .frame(height: 5.5)
    }

    private func mixLegendItem(_ title: String, _ val: Int64, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text("\(title) \(Fmt.tokens(val))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(fgSecondary)
        }
    }

    // 2.5 Per-Agent Official Subscription Quotas & Budget Card
    private func quotaBarColor(pct: Double, fallback: Color) -> Color {
        if pct >= 85.0 { return Color(red: 0.94, green: 0.27, blue: 0.27) }
        if pct >= 60.0 { return Color(red: 0.96, green: 0.62, blue: 0.04) }
        if pct > 0.0 { return fallback }
        return isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.18)
    }

    private func fmtPct(_ pct: Double) -> String {
        if abs(pct.rounded() - pct) < 0.05 {
            return "\(Int(pct.rounded()))%"
        }
        return String(format: "%.1f%%", pct)
    }

    private func quotasCard(quotas: [AgentQuota]) -> some View {
        let cols = [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8),
        ]
        return GlassCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("各 Agent 额度")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(fgPrimary)
                    Spacer()
                    Text("订阅窗口 · 预算进度")
                        .font(.system(size: 10))
                        .foregroundStyle(fgMuted)
                }

                LazyVGrid(columns: cols, spacing: 7) {
                    ForEach(quotas) { q in
                        agentQuotaTile(q)
                    }
                }
            }
        }
    }

    private func agentQuotaTile(_ q: AgentQuota) -> some View {
        let accent = Fmt.toolColor(q.short)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(q.short)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(accent.opacity(0.18))
                    )

                Text(q.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(fgPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if q.agent == "workbuddy" {
                    Button {
                        withAnimation(.snappy(duration: 0.16)) {
                            editingWbBudget.toggle()
                        }
                    } label: {
                        Text(editingWbBudget ? "完成" : (q.plan == "未设预算" ? "设预算" : q.plan))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(accent.opacity(editingWbBudget ? 0.28 : 0.16))
                            )
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(q.agent == "claude_code" ? q.footnote : q.plan)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(fgMuted)
                        .lineLimit(1)
                }
            }

            if q.agent == "workbuddy" && editingWbBudget {
                HStack(spacing: 4) {
                    ForEach([10.0, 20.0, 50.0, 100.0], id: \.self) { val in
                        Button {
                            store.setWorkBuddyBudget(usd: val)
                            withAnimation(.snappy(duration: 0.16)) { editingWbBudget = false }
                        } label: {
                            Text("$\(Int(val))")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(fgPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(accent.opacity(0.22))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        store.setWorkBuddyBudget(usd: nil)
                        withAnimation(.snappy(duration: 0.16)) { editingWbBudget = false }
                    } label: {
                        Text("清除")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(fgSecondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            } else if q.windows.isEmpty {
                Text("暂无本地额度记录")
                    .font(.system(size: 10))
                    .foregroundStyle(fgMuted)
                    .padding(.top, 2)
            } else {
                VStack(alignment: .leading, spacing: 4.5) {
                    ForEach(q.windows.prefix(2)) { win in
                        let pct = win.used_pct
                        let barCol = quotaBarColor(pct: pct ?? 0, fallback: accent)
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 4) {
                                Text(win.label)
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(fgSecondary)
                                    .frame(minWidth: 20, alignment: .leading)

                                if let pct {
                                    Text(fmtPct(pct))
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(pct >= 60 ? barCol : fgPrimary)
                                }

                                Spacer(minLength: 4)

                                Text(win.detail)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(fgSecondary)
                                    .lineLimit(1)
                            }

                            GeometryReader { geo in
                                let ratio = pct != nil ? min(1.0, max(0.0, pct! / 100.0)) : 0.0
                                ZStack(alignment: .leading) {
                                    Capsule().fill(isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                                    if ratio > 0 {
                                        Capsule()
                                            .fill(
                                                LinearGradient(
                                                    colors: [barCol.opacity(0.82), barCol],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: max(4, geo.size.width * CGFloat(ratio)))
                                    }
                                }
                            }
                            .frame(height: 3.5)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7.5)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.045) : Color.black.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.06),
                    lineWidth: 0.6
                )
        )
    }

    // 3. Per-Model Ranking Card
    private func modelsCard(block: PeriodBlock) -> some View {
        let list = Array(block.models.prefix(5))
        let maxTok = max(1, list.map(\.total).max() ?? 1)

        return GlassCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("分模型消耗")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(fgPrimary)
                    Spacer()
                    Text("Token · 占比 · 折算")
                        .font(.system(size: 10))
                        .foregroundStyle(fgMuted)
                }

                if list.isEmpty {
                    Text("当前范围暂无模型调用记录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(fgSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 7) {
                        ForEach(list) { m in
                            let col = Fmt.familyColor(m.family)
                            VStack(spacing: 3.5) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(col)
                                        .frame(width: 6.5, height: 6.5)

                                    Text(m.label)
                                        .font(.system(size: 11.8, weight: .semibold))
                                        .foregroundStyle(fgPrimary)
                                        .lineLimit(1)

                                    if let src = m.tools.first {
                                        Text(src)
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(Fmt.toolColor(src))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(
                                                RoundedRectangle(cornerRadius: 4)
                                                    .fill(Fmt.toolColor(src).opacity(0.18))
                                            )
                                    }

                                    Spacer(minLength: 6)

                                    Text(Fmt.tokens(m.total))
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(fgPrimary)
                                        .frame(width: 56, alignment: .trailing)

                                    Text(String(format: "%.1f%%", m.token_share * 100))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(fgSecondary)
                                        .frame(width: 42, alignment: .trailing)

                                    Text(m.priced ? Fmt.cost(m.cost) : "—")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(m.priced ? costGreen : fgMuted)
                                        .frame(width: 58, alignment: .trailing)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                                        Capsule()
                                            .fill(
                                                LinearGradient(
                                                    colors: [col.opacity(0.85), col],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: max(4, geo.size.width * CGFloat(Double(m.total) / Double(maxTok))))
                                    }
                                }
                                .frame(height: 3.5)
                            }
                        }
                    }
                }
            }
        }
    }

    // 4. Footer: Quick 7d/Month jump + Actions
    private func footerBar(payload: MenubarPayload) -> some View {
        let w = payload.periods["7d"]?.total
        let m = payload.periods["month"]?.total

        return HStack(spacing: 8) {
            if let w {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { store.selectedPeriod = "7d" }
                } label: {
                    HStack(spacing: 5) {
                        Text("近7天")
                            .foregroundStyle(fgSecondary)
                        Text(Fmt.tokens(w.total))
                            .fontWeight(.semibold)
                            .foregroundStyle(fgPrimary)
                        Text(Fmt.cost(w.cost))
                            .foregroundStyle(costGreen)
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(SpecularPillBackground(highlighted: store.selectedPeriod == "7d"))
                }
                .buttonStyle(.plain)
            }

            if let m {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { store.selectedPeriod = "month" }
                } label: {
                    HStack(spacing: 5) {
                        Text("本月")
                            .foregroundStyle(fgSecondary)
                        Text(Fmt.tokens(m.total))
                            .fontWeight(.semibold)
                            .foregroundStyle(fgPrimary)
                        Text(Fmt.cost(m.cost))
                            .foregroundStyle(costGreen)
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(SpecularPillBackground(highlighted: store.selectedPeriod == "month"))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if !store.statusNote.isEmpty {
                Text(store.statusNote)
                    .font(.system(size: 10))
                    .foregroundStyle(fgSecondary)
            }

            Button {
                store.refresh(rebuild: true)
            } label: {
                Text("重建缓存")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(fgSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(SpecularPillBackground(highlighted: false))
            }
            .buttonStyle(.plain)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(fgSecondary)
                    .frame(width: 24, height: 22)
                    .background(SpecularPillBackground(highlighted: false))
            }
            .buttonStyle(.plain)
            .help("退出 CodeBurnBar")
        }
    }
}

// MARK: - Floating Liquid Glass Panel Controller

final class GlassFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: GlassFloatingPanel!
    private var glassView: NSGlassEffectView!
    private var hostingView: NSHostingView<CodeBurnPopoverView>!
    private let store = UsageStore()
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupGlassPanel()

        store.onTitleUpdate = { [weak self] text in
            self?.updateStatusButton(text: text)
        }
        store.onGlassStyleChange = { [weak self] isClear in
            self?.glassView.style = isClear ? .clear : .regular
        }
        store.startPolling()

        // Optional preview rendering mode for automated screenshot QA
        if let idx = CommandLine.arguments.firstIndex(of: "--preview-out"),
           idx + 1 < CommandLine.arguments.count
        {
            let outPath = CommandLine.arguments[idx + 1]
            let prevView = store.historyView
            let prevRange = store.historyRange
            let prevMetric = store.historyMetric
            let prevScale = store.historyScale
            if let vi = CommandLine.arguments.firstIndex(of: "--preview-view"),
               vi + 1 < CommandLine.arguments.count,
               let m = HistoryViewMode(rawValue: CommandLine.arguments[vi + 1])
            {
                store.historyView = m
            }
            if let ri = CommandLine.arguments.firstIndex(of: "--preview-range"),
               ri + 1 < CommandLine.arguments.count,
               let r = HistoryRange(rawValue: CommandLine.arguments[ri + 1])
            {
                store.historyRange = r
            }
            if let mi = CommandLine.arguments.firstIndex(of: "--preview-metric"),
               mi + 1 < CommandLine.arguments.count,
               let mt = HistoryMetric(rawValue: CommandLine.arguments[mi + 1])
            {
                store.historyMetric = mt
            }
            if let si = CommandLine.arguments.firstIndex(of: "--preview-scale"),
               si + 1 < CommandLine.arguments.count,
               let sc = HistoryScaleMode(rawValue: CommandLine.arguments[si + 1])
            {
                store.historyScale = sc
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.renderPreview(to: outPath)
                // Restore persisted defaults so QA preview runs don't overwrite user preferences
                self?.store.historyView = prevView
                self?.store.historyRange = prevRange
                self?.store.historyMetric = prevMetric
                self?.store.historyScale = prevScale
                NSApp.terminate(nil)
            }
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusButton(text: "…")
        if let btn = statusItem.button {
            btn.target = self
            btn.action = #selector(onStatusBarClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func updateStatusButton(text: String) {
        guard let btn = statusItem.button else { return }
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: NSColor.systemOrange))
        if let img = NSImage(systemSymbolName: "flame.fill", accessibilityDescription: "CodeBurn")?.withSymbolConfiguration(cfg) {
            img.isTemplate = false
            btn.image = img
            btn.imagePosition = .imageLeading
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        ]
        btn.attributedTitle = NSAttributedString(string: " " + text, attributes: attrs)
    }

    private func setupGlassPanel() {
        let rootView = CodeBurnPopoverView(store: store, onClose: { [weak self] in
            self?.hidePanel()
        })
        hostingView = NSHostingView(rootView: rootView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        glassView = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 556, height: 520))
        glassView.style = .regular
        glassView.cornerRadius = 22
        glassView.contentView = hostingView

        panel = GlassFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 556, height: 520),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = false
        panel.contentView = glassView
    }

    @objc private func onStatusBarClick(_ sender: AnyObject?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "立即刷新", action: #selector(menuRefresh), keyEquivalent: "")
            menu.addItem(withTitle: "打开完整 Web 看板", action: #selector(menuOpenWeb), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 CodeBurnBar", action: #selector(menuQuit), keyEquivalent: "")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }

        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    @objc private func menuRefresh() { store.refresh(rebuild: false) }
    @objc private func menuOpenWeb() { store.openWebDashboard() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    private func showPanel() {
        store.refresh(rebuild: false)
        hostingView.layoutSubtreeIfNeeded()
        let fit = hostingView.fittingSize
        let panelW: CGFloat = 556
        let panelH = max(360, fit.height)

        var origin = NSPoint(x: 200, y: 400)
        if let btn = statusItem.button, let btnWin = btn.window {
            let btnRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil))
            let screenFrame = (btnWin.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var x = btnRect.midX - panelW / 2
            x = max(screenFrame.minX + 10, min(screenFrame.maxX - panelW - 10, x))
            let y = btnRect.minY - panelH - 8
            origin = NSPoint(x: round(x), y: round(y))
        }

        panel.setFrame(NSRect(origin: origin, size: NSSize(width: panelW, height: panelH)), display: true)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.hidePanel()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 53 { // Escape
                self?.hidePanel()
                return nil
            }
            return ev
        }
    }

    private func hidePanel() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
        panel.orderOut(nil)
    }

    private func renderPreview(to path: String) {
        let previewRoot = ZStack {
            // Vivid macOS-style backdrop to demonstrate glass translucency & contrast
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.13, blue: 0.24),
                    Color(red: 0.16, green: 0.10, blue: 0.26),
                    Color(red: 0.07, green: 0.18, blue: 0.22),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color(red: 0.98, green: 0.45, blue: 0.16).opacity(0.35))
                .frame(width: 240, height: 240)
                .blur(radius: 60)
                .offset(x: -160, y: -120)
            Circle()
                .fill(Color(red: 0.18, green: 0.78, blue: 0.45).opacity(0.28))
                .frame(width: 260, height: 260)
                .blur(radius: 65)
                .offset(x: 150, y: 120)

            CodeBurnPopoverView(store: store, onClose: {})
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color(red: 0.09, green: 0.11, blue: 0.16).opacity(0.68))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.45), .white.opacity(0.10), .white.opacity(0.28)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.0
                        )
                )
                .shadow(color: .black.opacity(0.50), radius: 28, y: 12)
                .padding(28)
        }
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: previewRoot)
        renderer.scale = 2.0
        if let cg = renderer.cgImage {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }
    }
}

// MARK: - Entry Point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
