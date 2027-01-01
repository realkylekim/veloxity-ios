import Foundation

enum Fault: Error {
    case interrupted, background, pressure, serious, critical, model, context, sampler, batch, tokenization, decode
}

// Kept independent of UIKit and llama so the CLI and stop rules can be checked off device.
struct ProbePlan {
    enum Invalid: Error { case arguments }
    let variants: [String]
    let turns: Int
    let cap: Int
    let seconds: Int

    init(arguments: [String]) throws {
        func value(_ key: String, default fallback: String) throws -> String {
            guard let i = arguments.firstIndex(of: key) else { return fallback }
            guard i + 1 < arguments.count, arguments.lastIndex(of: key) == i else { throw Invalid.arguments }
            return arguments[i + 1]
        }
        let soak = arguments.contains("--minutes")
        let options = try value("--variants", default: soak ? "backend" : "baseline,cow,backend")
        let names = options.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard names.allSatisfy({ ["baseline", "cow", "backend"].contains($0) }),
              !soak || names.count == 1,
              let minutes = try Int(value("--minutes", default: "0")),
              soak ? [15, 30].contains(minutes) : minutes == 0,
              let turns = try Int(value("--turns", default: "4")), (1...20).contains(turns),
              let cap = try Int(value("--tokens", default: "32")), (1...512).contains(cap)
        else { throw Invalid.arguments }
        self.variants = names
        self.turns = turns
        self.cap = cap
        self.seconds = 60 * minutes
    }

    static func safetyStop(thermal: ProcessInfo.ThermalState, available: Int, soak: Bool) -> Fault? {
        if thermal == .critical { return .critical }
        if soak && thermal == .serious { return .serious }
        if available > 0 && available < 256 * 1024 * 1024 { return .pressure }
        return nil
    }

    // Finish a complete turn before the duration check. Thermal, memory and user stop
    // checks are independent and also run between native batches and sampled tokens.
    func needsTurn(completed: Int, elapsed: Double) -> Bool {
        seconds == 0 ? completed < turns : elapsed < Double(seconds)
    }
}
