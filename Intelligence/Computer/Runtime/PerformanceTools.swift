import Foundation

/// What the Linux on this device costs, and how much it may take. A Dot reads this instead of guessing from a slow program.
@MainActor enum PerformanceTools {
    private static func say(_ key:String) -> String { L10n.string(key,table:.computer) }
    static func all(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which
        return [
            ComputerTools.tool("performance_look","What the Linux on this device costs right now: processor, memory, pictures, files, heat, how long starts took, and the mode it runs in.",[which],say("Measuring")) { input in
                try await work.act(agent,input["computer"],needs:.packages,tool:"performance_look",line:say("Measuring"),effect:.looks,detail:"") { session,computer in
                    guard let link = session.link as? LinuxLink else { throw AgentProblem("This only works on the Linux on this device.") }
                    let machine = link.machine, first = await read(machine), drawn = RuntimeKeeper.shared.drawn?()
                    try await Task.sleep(for:.seconds(1))
                    let now = await read(machine), later = RuntimeKeeper.shared.drawn?(), time = now.at.timeIntervalSince(first.at)
                    return ComputerTools.seen(text(first,now,pictures:Double((later?.pictures ?? 0) - (drawn?.pictures ?? 0)) / time,starts:RuntimeKeeper.shared.starts(computer.id)),session)
                }
            },
            ComputerTools.tool("performance_set","How much of the device its Linux may take. Automatic is right nearly always and adapts to heat, battery and memory by itself. Go back to it when the work is done.",[
                .init("mode",.choice(RuntimePlan.Mode.allCases.map(\.rawValue)),"what to use",needed:true),.init("frames",.number,"for custom: most pictures in a second, 10 to 120"),
                .init("memory",.number,"for custom: megabytes programs may hold, 0 for what fits"),which],say("Changing the performance")) { input in
                guard let mode = input["mode"].flatMap(RuntimePlan.Mode.init) else { throw AgentProblem("The mode is one of " + RuntimePlan.Mode.allCases.map(\.rawValue).joined(separator:", ") + ".") }
                return try await work.act(agent,input["computer"],needs:.packages,tool:"performance_set",line:say("Changing the performance"),effect:.changes,detail:mode.rawValue) { session,_ in
                    guard session.link is LinuxLink else { throw AgentProblem("This only works on the Linux on this device.") }
                    var plan = RuntimePlan.load(); plan.mode = mode
                    if mode == .custom {
                        if let frames = input.number("frames").map({ Int($0) }) { plan.frames = min(120,max(10,frames)) }
                        if let memory = input.number("memory").map({ Int($0) }) { plan.memory = memory <= 0 ? 0 : min(16_384,max(256,memory)) }
                    }
                    RuntimeKeeper.shared.choose(plan)
                    return AgentOutcome(text:"It runs in the mode \(mode.rawValue) now.")
                }
            }
        ]
    }
    @concurrent private static func read(_ machine:String) async -> RuntimeReading { RuntimeMeter.read(machine) }
    nonisolated static func text(_ a:RuntimeReading,_ b:RuntimeReading,pictures:Double,starts:[RuntimeKeeper.Start]) -> String {
        func mb(_ n:UInt64) -> String { "\(n >> 20) MB" }
        let time = max(0.001,b.at.timeIntervalSince(a.at)), f = b.figures
        func rate(_ x:UInt64,_ y:UInt64) -> String { String(format:"%.1f MB/s",Double(y &- min(x,y)) / time / 1_048_576) }
        var lines = [
            "Mode: \(RuntimePlan.load().mode.rawValue). Programs are interpreted (\(RuntimeBackend.all[0].machines.joined(separator:", "))), not run by the processor itself.",
            String(format:"Processor: %.2f cores for Linux programs, %.2f for the rest of the app",b.linux,b.app),
            "Memory of Linux programs: \(mb(f.usedBytes)) held, \(mb(f.virtualBytes)) asked for" + (f.limitBytes > 0 ? ", at most \(mb(f.limitBytes))" : ""),
            "Memory of the whole app: \(mb(b.held)) of \(mb(b.ceiling)), \(mb(b.squeezed)) of it compressed",
            "Files: read \(rate(a.figures.readBytes,f.readBytes)), written \(rate(a.figures.writtenBytes,f.writtenBytes))",
            String(format:"Pictures drawn: %.0f in a second",pictures),"Heat: " + ["normal","a little warm","hot, work is slowed down","too hot, work stands still"][min(3,b.heat.rawValue)]
        ]
        if !starts.isEmpty { lines.append("Starts: " + starts.map { "\($0.kind.rawValue) \(String(format:"%.2f",$0.seconds)) s" }.joined(separator:", ")) }
        return lines.joined(separator:"\n")
    }
}
