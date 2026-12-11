import Foundation

/// `DevSpace --memory`: what's in memory and what DevSpace would suggest stopping. Read-only.
enum MemoryDump {
    static func run() -> Never {
        let started = Date()
        let tools = ToolScanner.live()
        let stats = MemoryStats.current()
        print(String(format: "Scan %.2fs", Date().timeIntervalSince(started)))
        print("Memory pressure: \(stats.pressure.title) · \(stats.used.formattedMemory) of \(stats.total.formattedMemory) used"
            + " · compressed \(stats.compressed.formattedMemory) · swap \(stats.swapUsed.formattedMemory)")
        let marks: [Impact: String] = [.safe: "🟢", .rebuild: "🟠", .data: "🔴"]
        for group in ToolGroup.allCases {
            let items = tools.filter { $0.group == group }.sorted { $0.footprint > $1.footprint }
            guard !items.isEmpty else { continue }
            print("\n== \(group.title)  \(items.reduce(0) { $0 + $1.footprint }.formattedMemory)")
            for item in items {
                let size = item.footprint.formattedMemory.padding(toLength: 10, withPad: " ", startingAt: 0)
                let mark = item.action == .none ? "ℹ️" : marks[item.impact]!
                let badge = item.badge.map { " [\($0.text)]" } ?? ""
                let lock = item.lockedReason.map { " 🔒 \($0)" } ?? ""
                let action = item.action == .none ? "" : " → \(item.actionTitle)"
                print("  \(mark)\(item.isSuggested ? "★" : " ") \(size) \(item.title)\(badge)\(lock)\(action)")
                if let detail = item.detail { print("              \(detail)") }
            }
        }
        let suggested = tools.filter(\.isSuggested)
        print("\n★ Suggested to stop: \(suggested.reduce(0) { $0 + $1.footprint }.formattedMemory) · dev tools total \(tools.reduce(0) { $0 + $1.footprint }.formattedMemory)")
        exit(0)
    }
}
