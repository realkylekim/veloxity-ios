import Foundation
import SQLite3
import UIKit

/// The full text of small libraries, so an answer is found even when no title names it. Large ones are searched by title.
actor KnowledgeIndex {
    static let shared = KnowledgeIndex()
    /// Beyond this an index would cost more room and battery than it gives.
    static let most = 60_000
    private var db:OpaquePointer?
    private var working = Set<UUID>()
    private static let copy = unsafeBitCast(-1,to:sqlite3_destructor_type.self)

    private func base() -> OpaquePointer? {
        if let db { return db }
        guard sqlite3_open_v2(KnowledgeShelf.folder.appending(path:"index.sqlite").path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION,nil) == SQLITE_OK else { db = nil; return nil }
        sqlite3_exec(db,"PRAGMA journal_mode=WAL;CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(title,body,library UNINDEXED,path UNINDEXED,tokenize='trigram');CREATE TABLE IF NOT EXISTS done(library TEXT PRIMARY KEY,at INTEGER,whole INTEGER);",nil,nil,nil)
        return db
    }
    private func run(_ sql:String,_ values:[String]) -> [[String]] {
        guard let db = base() else { return [] }
        var step:OpaquePointer?, rows = [[String]]()
        guard sqlite3_prepare_v2(db,sql,-1,&step,nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(step) }
        for (index,value) in values.enumerated() { sqlite3_bind_text(step,Int32(index + 1),value,-1,Self.copy) }
        while sqlite3_step(step) == SQLITE_ROW { rows.append((0..<sqlite3_column_count(step)).map { sqlite3_column_text(step,$0).map { String(cString:$0) } ?? "" }) }
        return rows
    }
    /// Goes on where it stopped, and rests when the phone is warm or low on power.
    func build(_ library:KnowledgeLibrary) async {
        guard !working.contains(library.id), let archive = try? KnowledgeShelf.shared.archive(library), archive.count <= Self.most else { return }
        let id = library.id.uuidString
        var state = run("SELECT at,whole FROM done WHERE library=?",[id]).first.map { (Int($0[0]) ?? 0,$0[1] == "1") } ?? (0,false)
        guard !state.1 else { return }
        working.insert(library.id)
        defer { working.remove(library.id) }
        while state.0 < archive.count {
            guard KnowledgeShelf.shared.library(library.id) != nil, !Task.isCancelled else { return }
            if ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { try? await Task.sleep(for:.seconds(20)); continue }
            sqlite3_exec(base(),"BEGIN",nil,nil,nil)
            let end = min(archive.count,state.0 + 60)
            for index in state.0..<end {
                autoreleasepool {
                    guard let entry = try? archive.entry(index), entry.space == archive.article, entry.target == nil, archive.isText(entry), let data = try? archive.content(entry) else { return }
                    let text = ArticleText(data,links:0)
                    _ = run("INSERT INTO pages(title,body,library,path) VALUES(?,?,?,?)",[entry.title,String(text.parts.joined(separator:"\n").prefix(12000)),id,entry.path])
                }
            }
            _ = run("INSERT OR REPLACE INTO done(library,at,whole) VALUES(?,?,?)",[id,String(end),end >= archive.count ? "1" : "0"])
            sqlite3_exec(base(),"COMMIT",nil,nil,nil)
            state.0 = end
            await Task.yield()
        }
    }
    func resume() async { for library in KnowledgeShelf.shared.ready { await build(library) } }
    func search(_ words:[String],in library:UUID,most:Int) -> [(title:String,path:String)] {
        // The index holds groups of three letters. Shorter words are looked for in titles instead.
        let long = words.filter { $0.count > 2 }.prefix(12)
        guard !long.isEmpty else { return [] }
        let match = long.map { "\"" + $0.replacingOccurrences(of:"\"",with:"") + "\"" }.joined(separator:" OR ")
        return run("SELECT title,path FROM pages WHERE pages MATCH ? AND library=? ORDER BY bm25(pages,6.0,1.0) LIMIT \(most)",[match,library.uuidString]).map { ($0[0],$0[1]) }
    }
    func forget(_ id:UUID) { _ = run("DELETE FROM pages WHERE library=?",[id.uuidString]); _ = run("DELETE FROM done WHERE library=?",[id.uuidString]) }
}
