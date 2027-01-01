import Foundation

// Host-only. Run the two-file Swift command in README.md.
@main enum PlanChecks {
    static func main() throws {
        let standard = try ProbePlan(arguments: ["VXProbe"])
        precondition(standard.variants == ["baseline", "cow", "backend"])
        precondition(standard.turns == 4 && standard.cap == 32 && standard.seconds == 0)
        precondition(standard.needsTurn(completed: 3, elapsed: 1801))
        precondition(!standard.needsTurn(completed: 4, elapsed: 0))
        let twenty = try ProbePlan(arguments: ["--turns", "20", "--tokens", "160", "--variants", "cow,baseline"])
        precondition(twenty.turns == 20 && twenty.cap == 160 && twenty.variants == ["cow", "baseline"])
        precondition(!twenty.needsTurn(completed: 20, elapsed: 19))
        for minutes in [15, 30] {
            let soak = try ProbePlan(arguments: ["--minutes", String(minutes), "--turns", "20"])
            precondition(soak.seconds == 60 * minutes && soak.variants == ["backend"])
            precondition(soak.needsTurn(completed: 20, elapsed: Double(soak.seconds) - 0.01))
            precondition(!soak.needsTurn(completed: 20, elapsed: Double(soak.seconds)))
        }
        for bad in [["--minutes"], ["--minutes","1"], ["--minutes","0"], ["--minutes","15","--variants","cow,backend"],
                    ["--turns","21"], ["--turns","0"], ["--turns","1","--turns","4"],
                    ["--variants",""], ["--variants","wrong"], ["--tokens","513"]] {
            precondition((try? ProbePlan(arguments: bad)) == nil)
        }
        precondition(ProbePlan.safetyStop(thermal: .critical, available: 0, soak: false) == .critical)
        precondition(ProbePlan.safetyStop(thermal: .serious, available: 0, soak: false) == nil)
        precondition(ProbePlan.safetyStop(thermal: .serious, available: 0, soak: true) == .serious)
        precondition(ProbePlan.safetyStop(thermal: .fair, available: 256 << 20, soak: true) == nil)
        precondition(ProbePlan.safetyStop(thermal: .nominal, available: (256 << 20) - 1, soak: false) == .pressure)
        print("PASS VXProbe arguments, duration boundary, thermal and memory rules")
    }
}
