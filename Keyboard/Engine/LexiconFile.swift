import Foundation

/// A sorted table of keys that stays on disk. The file is mapped, so its pages
/// are clean: the system can drop them at any moment and they never count
/// against the small memory allowance of a keyboard.
///
/// Built by `Scripts/Keyboard/build.py`.
final class LexiconFile:@unchecked Sendable {
    struct Entry {
        let text:String
        /// Lower is more common.
        let cost:Int
        let a:Int, b:Int
        let offensive:Bool
    }
    private let data:Data
    private let base:UnsafeRawPointer
    private let wide:Bool
    let keyCount:Int, entryCount:Int
    private let keyOffsets:Int, units:Int, starts:Int, entries:Int, text:Int
    /// The spelling of every syllable, one list for each way of writing it.
    let spellings:[[String]]
    private let auxiliary:Int
    let auxiliarySize:Int
    var size:Int { data.count }

    init?(_ url:URL) {
        guard let data = try? Data(contentsOf:url,options:.alwaysMapped), data.count > 48,
              data.prefix(4) == Data("VXK1".utf8) else { return nil }
        self.data = data
        // The mapping belongs to `data`, which lives as long as this object.
        base = data.withUnsafeBytes { $0.baseAddress! }
        let base = base
        func field(_ index:Int) -> Int { Int(base.loadUnaligned(fromByteOffset:4 + index * 4,as:UInt32.self)) }
        wide = field(0) == 2
        keyCount = field(1)
        let unitCount = field(2)
        entryCount = field(3)
        let textSize = field(4), spellingSize = field(6)
        auxiliarySize = field(7)
        func padded(_ value:Int) -> Int { (value + 3) & ~3 }
        keyOffsets = 48
        units = keyOffsets + (keyCount + 1) * 4
        starts = padded(units + unitCount * (wide ? 2 : 1))
        entries = starts + (keyCount + 1) * 4
        text = entries + entryCount * 12
        let spelling = padded(text + textSize)
        auxiliary = padded(spelling + spellingSize)
        guard auxiliary + auxiliarySize <= data.count else { return nil }
        spellings = data[spelling..<spelling + spellingSize].split(separator:0,omittingEmptySubsequences:true)
            .map { String(decoding:$0,as:UTF8.self).components(separatedBy:"\n") }
    }

    @inline(__always) private func offset(_ key:Int) -> Int { Int(base.loadUnaligned(fromByteOffset:keyOffsets + key * 4,as:UInt32.self)) }
    @inline(__always) func length(_ key:Int) -> Int { offset(key + 1) - offset(key) }
    @inline(__always) func unit(_ key:Int,_ depth:Int) -> Int {
        let at = offset(key) + depth
        return wide ? Int(base.loadUnaligned(fromByteOffset:units + at * 2,as:UInt16.self)) : Int(base.load(fromByteOffset:units + at,as:UInt8.self))
    }
    var everything:Range<Int> { 0..<keyCount }

    /// The keys in `range` whose unit at `depth` lies in `wanted`. All keys in the range share their first `depth` units.
    func narrow(_ range:Range<Int>,_ depth:Int,_ wanted:ClosedRange<Int>) -> Range<Int> {
        func bound(_ value:Int) -> Int {
            var low = range.lowerBound, high = range.upperBound
            while low < high {
                let middle = (low + high) / 2
                let here = length(middle) > depth ? unit(middle,depth) : -1
                if here < value { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let first = bound(wanted.lowerBound)
        guard first < range.upperBound else { return first..<first }
        return first..<max(first,bound(wanted.upperBound + 1))
    }
    func narrow(_ range:Range<Int>,_ depth:Int,_ unit:Int) -> Range<Int> { narrow(range,depth,unit...unit) }

    /// The different units that follow in a range, with the keys under each.
    func branches(_ range:Range<Int>,_ depth:Int,_ body:(Int,Range<Int>)->Bool) {
        var at = range.lowerBound
        while at < range.upperBound, length(at) <= depth { at += 1 }
        while at < range.upperBound {
            let value = unit(at,depth)
            let part = narrow(at..<range.upperBound,depth,value)
            guard !part.isEmpty, body(value,part) else { return }
            at = part.upperBound
        }
    }
    /// The key that ends exactly here, if there is one. It always sorts first.
    func exact(_ range:Range<Int>,_ depth:Int) -> Int? {
        guard let first = range.first, length(first) == depth else { return nil }
        return first
    }
    func entries(_ key:Int) -> Range<Int> {
        let low = Int(base.loadUnaligned(fromByteOffset:starts + key * 4,as:UInt32.self))
        return low..<Int(base.loadUnaligned(fromByteOffset:starts + key * 4 + 4,as:UInt32.self))
    }
    @inline(__always) func cost(_ entry:Int) -> Int { Int(base.loadUnaligned(fromByteOffset:entries + entry * 12 + 6,as:Int16.self)) }
    @inline(__always) func marks(_ entry:Int) -> (Int,Int) {
        (Int(base.loadUnaligned(fromByteOffset:entries + entry * 12 + 8,as:UInt16.self)),Int(base.loadUnaligned(fromByteOffset:entries + entry * 12 + 10,as:UInt16.self)))
    }
    /// `letter` turns a unit back into a character for words that are spelled like their key.
    func read(_ entry:Int,key:Int,letter:(Int)->Character = { Character(UnicodeScalar(UInt8($0))) }) -> Entry {
        let at = entries + entry * 12
        let flags = base.load(fromByteOffset:at + 5,as:UInt8.self)
        let (a,b) = marks(entry)
        let word:String
        if flags & 2 != 0 { word = String((0..<length(key)).map { letter(unit(key,$0)) }) }
        else {
            let start = text + Int(base.loadUnaligned(fromByteOffset:at,as:UInt32.self))
            let count = Int(base.load(fromByteOffset:at + 4,as:UInt8.self))
            word = String(decoding:UnsafeRawBufferPointer(start:base + start,count:count),as:UTF8.self)
        }
        return Entry(text:word,cost:cost(entry),a:a,b:b,offensive:flags & 1 != 0)
    }
    func auxiliaryInt(_ index:Int) -> Int { Int(base.loadUnaligned(fromByteOffset:auxiliary + index * 4,as:UInt32.self)) }
    @inline(__always) func auxiliaryShort(_ byte:Int) -> Int { Int(base.loadUnaligned(fromByteOffset:auxiliary + byte,as:Int16.self)) }
    @inline(__always) func auxiliaryWord(_ byte:Int) -> Int { Int(base.loadUnaligned(fromByteOffset:auxiliary + byte,as:UInt16.self)) }
}

/// Finds the packs in whichever bundle carries them, and maps each one once.
enum LexiconStore {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var open:[String:LexiconFile] = [:]
    /// The extension carries the data. The app reads the same copy inside it.
    static let bundle:Bundle = {
        if Bundle.main.url(forResource:"Layouts",withExtension:"json") != nil { return .main }
        let plugins = Bundle.main.builtInPlugInsURL?.appending(path:"VeloxityKeyboard.appex")
        return plugins.flatMap(Bundle.init(url:)) ?? .main
    }()
    static func url(_ name:String,_ type:String = "vxk") -> URL? { bundle.url(forResource:name,withExtension:type) }
    static func file(_ name:String) -> LexiconFile? {
        lock.withLock {
            if let found = open[name] { return found }
            guard let url = url(name), let file = LexiconFile(url) else { return nil }
            open[name] = file
            return file
        }
    }
    static func release(except names:Set<String> = []) { lock.withLock { open = open.filter { names.contains($0.key) } } }
}
