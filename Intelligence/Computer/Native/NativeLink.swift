import Combine
import Foundation

/// Only the reader queue touches the unfinished line and the next delivery.
private final class PartLines:@unchecked Sendable {
    private let reader = DispatchQueue(label:"computer.parts")
    private var partial = Data(), skipping = false, scheduled = false
    private var batch:[DotValue] = []
    private let limit = 16 * 1024 * 1024

    func heard(_ data:Data,_ deliver:@escaping @MainActor @Sendable ([DotValue])->Void) {
        reader.async { [self] in
            var start = data.startIndex
            while start < data.endIndex {
                let end = data[start...].firstIndex(of:10) ?? data.endIndex
                if end - start > limit - partial.count { skipping = true; partial.removeAll() }
                if !skipping { partial.append(contentsOf:data[start..<end]) }
                guard end != data.endIndex else { break }
                if !skipping, !partial.isEmpty, String(data:partial,encoding:.utf8) != nil,
                   let line = try? JSONDecoder().decode(DotValue.self,from:partial), case .object = line {
                    batch.append(line)
                }
                partial.removeAll(keepingCapacity:partial.count < 65_536)
                skipping = false; start = end + 1
            }
            if !scheduled, !batch.isEmpty {
                scheduled = true
                reader.asyncAfter(deadline:.now() + .milliseconds(16)) { [self] in
                    scheduled = false
                    let lines = batch; batch = []
                    DispatchQueue.main.async { deliver(lines) }
                }
            }
        }
    }
}

@MainActor final class NativeLink:ObservableObject {
    typealias Reply = @MainActor (Result<DotValue,Error>)->Void
    @Published private(set) var programs:[UInt32:NativeProgram] = [:]
    @Published private(set) var ready = false
    private(set) var isOver = false
    let icons = PassthroughSubject<(String,Data),Never>()
    private let send:(Data)->Void
    private nonisolated let lines = PartLines()
    private var owners:[String:UInt32] = [:]
    private var waiting:[Int:(timer:Task<Void,Never>,reply:Reply)] = [:]
    // A pick uses n for the option itself. Keep replies to it out of the request space.
    private var serial = 65_536
    init(send:@escaping (Data)->Void) { self.send = send }

    nonisolated func heard(_ data:Data) {
        lines.heard(data) { [weak self] batch in
            guard let self else { return }
            for line in batch { receive(line) }
        }
    }

    func ended() {
        guard !isOver else { return }
        isOver = true; ready = false
        for program in programs.values { program.detach() }
        programs = [:]; owners = [:]
        for n in Array(waiting.keys) { finish(n,.failure(ComputerFault.lost)) }
        icons.send(completion:.finished)
    }

    func open(_ win:UInt32) { programs[win]?.open() }
    func leave(_ win:UInt32) { programs[win]?.leave() }
    func icon(_ name:String,size:Int = 48) {
        guard !name.isEmpty, name.utf8.count <= 1024, (1...512).contains(size) else { return }
        tell(["do":"icon","name":.text(name),"size":.number(Double(size))])
    }

    @discardableResult func command(_ value:DotValue) async throws -> DotValue {
        guard case .object(let fields) = value, value["do"] != "pick" else { throw ComputerFault.unsupported }
        let n = next()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reply in
                request(fields,n:n) { reply.resume(with:$0) }
            }
        } onCancel:{
            Task { @MainActor [weak self] in self?.finish(n,.failure(CancellationError())) }
        }
    }

    private func next() -> Int {
        repeat { serial = serial == 2_147_483_647 ? 65_537 : serial + 1 } while waiting[serial] != nil
        return serial
    }
    func tell(_ fields:[String:DotValue],reply:Reply? = nil) {
        if let reply { request(fields,n:next(),reply:reply) }
        else if !isOver, let data = try? JSONEncoder().encode(DotValue.object(fields)) { send(data + [10]) }
    }
    private func request(_ fields:[String:DotValue],n:Int,reply:@escaping Reply) {
        guard !isOver else { reply(.failure(ComputerFault.lost)); return }
        var payload = fields
        payload["n"] = .number(Double(n))
        guard fields["do"]?.partID != nil, fields["do"] != "pick",
              let data = try? JSONEncoder().encode(DotValue.object(payload)) else { reply(.failure(ComputerFault.unsupported)); return }
        let timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(10)) } catch { return }
            self?.finish(n,.failure(ComputerFault.timeout))
        }
        waiting[n] = (timer,reply)
        send(data + [10])
    }
    private func finish(_ n:Int,_ result:Result<DotValue,Error>) {
        guard let call = waiting.removeValue(forKey:n) else { return }
        call.timer.cancel(); call.reply(result)
    }

    func index(_ ids:Set<String>,of window:NativeProgram) {
        for id in ids {
            if window.tree[id] != nil || window.contextMenu?.tree[id] != nil { owners[id] = window.win }
            else if owners[id] == window.win { owners[id] = nil }
        }
    }
    private func remove(_ win:UInt32) {
        programs.removeValue(forKey:win)?.detach()
        owners = owners.filter { $0.value != win }
    }
    private func receive(_ line:DotValue) {
        guard !isOver else { return }
        switch line["t"].string {
        case "hello":
            guard line["version"] == 1 else { ended(); return }
            ready = true
        case "done":
            guard let n = line["n"].partInt() else { return }
            if line["error"].isNone { finish(n,.success(line)) }
            else { finish(n,.failure(AgentProblem(line["error"].partString(16_384) ?? ComputerFault.refused.rawValue))) }
        case "icon":
            guard let name = line["name"].partString(1024,empty:false), let png = line["png"].partString(2_800_000),
                  let bytes = Data(base64Encoded:png), bytes.starts(with:[137,80,78,71,13,10,26,10]) else { return }
            icons.send((name,bytes))
        case "rows","text","mark":
            guard let id = line["id"].partID, let win = owners[id] else { return }
            programs[win]?.receive(line)
        default:
            guard let number = line["win"].partInt(1...Int(UInt32.max)) else { return }
            let win = UInt32(number)
            switch line["t"].string {
            case "app":
                guard let kit = NativeProgram.Kit(rawValue:line["kit"].string), let pid = line["pid"].partInt(),
                      let program = line["program"].partString(1024) else { return }
                if let old = programs[win], old.pid == pid, old.program == program, old.kit == kit { return }
                if programs[win] != nil { remove(win) }
                programs[win] = NativeProgram(win:win,pid:pid,program:program,kit:kit,link:self)
            case "gone": remove(win)
            case "put","menu": programs[win]?.receive(line)
            default: break
            }
        }
    }
}
