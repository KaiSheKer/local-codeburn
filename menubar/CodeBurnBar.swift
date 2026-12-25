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

// MARK: - Data Store (Sidecar HTTP first, offline engine.py fallback)

@MainActor
final class UsageStore: ObservableObject {
    @Published var payload: MenubarPayload?
    @Published var selectedPeriod: String = "today"
    @Published var isRefreshing: Bool = false
    @Published var clearGlass: Bool = false
    @Published var statusNote: String = ""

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

// MARK: - GitHub-Style 52-Week Contribution Heatmap (Figure 1)

struct HeatmapCellInfo {
    let date: String
    let isOutOfRange: Bool
    let level: Int
    let day: HeatmapDay?
}

struct ContributionHeatmapView: View {
    let heatmap: [HeatmapDay]
    let todayStr: String
    let yearSummary: YearSummary
    var onClickDate: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredCell: HeatmapCellInfo?

    private var isDark: Bool { colorScheme == .dark }
    private var fgPrimary: Color { isDark ? .white : Color(white: 0.10) }
    private var fgSecondary: Color { isDark ? .white.opacity(0.68) : Color(white: 0.34) }
    private var fgMuted: Color { isDark ? .white.opacity(0.48) : Color(white: 0.48) }

    private static let monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private var gridData: (columns: [[HeatmapCellInfo]], monthLabels: [(Int, String)], earliestLabel: String, cellSize: CGFloat, gap: CGFloat) {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        let todayDate = df.date(from: todayStr) ?? Date()

        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // Sunday = 1 (Sun..Sat, Mon/Wed/Fri rows 1/3/5)

        var byDate: [String: HeatmapDay] = [:]
        byDate.reserveCapacity(heatmap.count)
        for h in heatmap { byDate[h.date] = h }

        // Start from the earliest date with tracked usage (capped to 53 weeks back)
        let activeDates = heatmap.filter { $0.total > 0 }.map { $0.date }.sorted()
        let maxStartBack = cal.date(byAdding: .day, value: -(52 * 7 + (cal.component(.weekday, from: todayDate) - 1)), to: todayDate) ?? todayDate
        let rawEarliest: Date = {
            if let firstStr = activeDates.first, let d = df.date(from: firstStr) {
                return max(maxStartBack, min(d, todayDate))
            }
            return cal.date(byAdding: .day, value: -83, to: todayDate) ?? todayDate
        }()

        let earliestWeekday = cal.component(.weekday, from: rawEarliest) // 1=Sun..7=Sat
        let startDate = cal.date(byAdding: .day, value: -(earliestWeekday - 1), to: rawEarliest) ?? rawEarliest
        let spanDays = max(0, cal.dateComponents([.day], from: startDate, to: todayDate).day ?? 0)
        let weeks = max(1, min(53, (spanDays / 7) + 1))

        let availWidth: CGFloat = 478.0
        let gap: CGFloat = weeks > 42 ? 2.0 : 2.5
        let rawCell = (availWidth - CGFloat(max(0, weeks - 1)) * gap) / CGFloat(weeks)
        let cellSize: CGFloat = min(13.0, max(7.4, floor(rawCell * 10.0) / 10.0))
        let pitch = cellSize + gap
        let totalGridWidth = CGFloat(weeks) * pitch - gap

        // Use quantile thresholds so single outlier spikes don't crush normal active days
        let positives = heatmap.map { $0.total }.filter { $0 > 0 }.sorted()
        func quantile(_ q: Double) -> Int64 {
            guard !positives.isEmpty else { return 0 }
            let idx = min(positives.count - 1, max(0, Int(Double(positives.count - 1) * q)))
            return positives[idx]
        }
        let q1 = quantile(0.25)
        let q2 = quantile(0.55)
        let q3 = quantile(0.82)

        func levelFor(_ v: Int64) -> Int {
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
                let offset = w * 7 + r
                let cur = cal.date(byAdding: .day, value: offset, to: startDate) ?? todayDate
                let ds = df.string(from: cur)
                let outOfRange = cur < rawEarliest || cur > todayDate
                let m = cal.component(.month, from: cur)
                let dom = cal.component(.day, from: cur)
                if !outOfRange {
                    if dom == 1 {
                        monthForCol = m
                    } else if w == 0 && monthForCol == nil {
                        monthForCol = m
                    }
                }
                let dayItem = byDate[ds]
                let lv = outOfRange ? -1 : levelFor(dayItem?.total ?? 0)
                col.append(HeatmapCellInfo(date: ds, isOutOfRange: outOfRange, level: lv, day: dayItem))
            }
            if let m = monthForCol, m != lastMonth {
                let xPos = CGFloat(w) * pitch
                let fitsRight = xPos + 20.0 <= totalGridWidth + 6.0
                let farFromPrev = mLabels.last.map { CGFloat(w - $0.0) * pitch >= 24.0 } ?? true
                if fitsRight && farFromPrev {
                    mLabels.append((w, Self.monthShort[m - 1]))
                    lastMonth = m
                }
            }
            cols.append(col)
        }

        let earliestStr = df.string(from: rawEarliest)
        let earliestLabel = earliestStr.prefix(4) == todayStr.prefix(4)
            ? String(earliestStr.dropFirst(5))
            : earliestStr
        return (cols, mLabels, earliestLabel, cellSize, gap)
    }

    private func cellFill(_ lv: Int) -> Color {
        switch lv {
        case 1: return Color(red: 0.055, green: 0.267, blue: 0.161) // #0e4429
        case 2: return Color(red: 0.000, green: 0.427, blue: 0.196) // #006d32
        case 3: return Color(red: 0.149, green: 0.651, blue: 0.255) // #26a641
        case 4: return Color(red: 0.224, green: 0.827, blue: 0.325) // #39d353
        default: return isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
        }
    }

    var body: some View {
        let data = gridData
        let cellSize = data.cellSize
        let gap = data.gap
        let pitch = cellSize + gap
        let corner = max(1.8, cellSize * 0.24)

        VStack(alignment: .leading, spacing: 7) {
            // Header + live hover inspection readout
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("历史 Token 活跃")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(fgPrimary)

                Spacer(minLength: 6)

                if let h = hoveredCell, !h.isOutOfRange {
                    if let d = h.day, d.total > 0 {
                        HStack(spacing: 5) {
                            Text(h.date)
                                .foregroundStyle(fgSecondary)
                            Text(Fmt.tokens(d.total))
                                .fontWeight(.semibold)
                                .foregroundStyle(Color(red: 0.224, green: 0.827, blue: 0.325))
                            Text("· \(Fmt.cost(d.cost))")
                                .foregroundStyle(fgSecondary)
                            if let top = d.top.first {
                                Text("· \(top.name == "unknown" ? "其他" : top.name)")
                                    .foregroundStyle(fgSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                    } else {
                        Text("\(h.date) · 无调用记录")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(fgSecondary)
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("\(data.earliestLabel)起 \(Fmt.tokens(yearSummary.total))")
                            .foregroundStyle(fgPrimary.opacity(0.9))
                        Text("活跃 \(yearSummary.active_days) 天")
                            .foregroundStyle(fgSecondary)
                        Text("连续 \(yearSummary.streak) 天")
                            .foregroundStyle(Color(red: 0.224, green: 0.827, blue: 0.325))
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                }
            }

            // Month labels row (aligned to exact week columns)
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

            // Weekday labels + dynamic interactive green grid from earliest tracked date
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
                            ctx.fill(path, with: .color(cellFill(cell.level)))

                            if hoveredCell?.date == cell.date {
                                ctx.stroke(path, with: .color(fgPrimary), lineWidth: 1.1)
                            } else if cell.level == 0 {
                                ctx.stroke(path, with: .color(isDark ? .white.opacity(0.08) : .black.opacity(0.06)), lineWidth: 0.5)
                            }
                        }
                    }
                }
                .frame(width: CGFloat(data.columns.count) * pitch - gap, height: 7 * pitch - gap)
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
            }

            // Footer matching Figure 1: caption left, Less ■■■■■ More right
            HStack {
                Text("悬停查看单日 Token · 点击打开大屏明细")
                    .font(.system(size: 9.5))
                    .foregroundStyle(fgMuted)
                Spacer()
                HStack(spacing: 3) {
                    Text("Less")
                        .font(.system(size: 9.5))
                        .foregroundStyle(fgSecondary)
                    ForEach(0..<5, id: \.self) { lv in
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(cellFill(lv))
                            .frame(width: 8, height: 8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 1.8)
                                    .stroke((isDark ? Color.white : Color.black).opacity(lv == 0 ? 0.12 : 0.08), lineWidth: 0.5)
                            )
                    }
                    Text("More")
                        .font(.system(size: 9.5))
                        .foregroundStyle(fgSecondary)
                }
            }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.renderPreview(to: outPath)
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
