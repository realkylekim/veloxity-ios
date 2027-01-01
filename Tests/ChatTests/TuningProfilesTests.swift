import XCTest
@testable import Veloxity

final class TuningProfilesTests: XCTestCase {
    private func fixture(revision:String = "1") -> LocalModel {
        LocalModel(repo:"fixture/test", revision:revision, file:"model-Q3_K_M.gguf",
                   digest:UUID().uuidString, size:100_000, architecture:"qwen35", license:"mit", context:8192)
    }

    func testDraftsAreScopedToVersionAndNeverChangeRuntime() throws {
        let model = fixture()
        let other = LocalModel(repo:model.repo, revision:"2", file:model.file, digest:model.digest,
                               size:model.size, architecture:model.architecture, license:model.license, context:model.context)
        defer { UserDefaults.standard.removeObject(forKey:TuningProfiles.key(model)) }
        let original = RuntimeTuning.load(model)
        var variant = original
        variant.temperature = 0.42
        try TuningProfiles.saveDraft(variant, model:model)
        try TuningProfiles.saveDraft(variant, model:model)
        XCTAssertEqual(TuningProfiles.drafts(model), [variant])
        XCTAssertTrue(TuningProfiles.drafts(other).isEmpty)
        XCTAssertEqual(RuntimeTuning.load(model), original)
        XCTAssertFalse(TuningProfiles.canRollback(model))
        XCTAssertThrowsError(try TuningProfiles.rollback(model))
        variant.topP = 2
        XCTAssertThrowsError(try TuningProfiles.saveDraft(variant, model:model))
        XCTAssertEqual(TuningProfiles.drafts(model).count, 1)
    }

    func testCorruptArchiveFailsClosedAndIsNeverReplaced() {
        let model = fixture()
        let key = TuningProfiles.key(model)
        let bytes = Data("unreadable".utf8)
        defer { UserDefaults.standard.removeObject(forKey:key) }
        UserDefaults.standard.set(bytes,forKey:key)
        XCTAssertTrue(TuningProfiles.drafts(model).isEmpty)
        XCTAssertFalse(TuningProfiles.canRollback(model))
        XCTAssertThrowsError(try TuningProfiles.saveDraft(.init(), model:model))
        XCTAssertEqual(UserDefaults.standard.data(forKey:key),bytes)
    }

    func testClosedTaskRouterNeverUsesPersonalityOrLooseKeywords() {
        XCTAssertEqual(TuningProfiles.route("chat", "What is 23 + 46?")?.task, .math)
        XCTAssertEqual(TuningProfiles.route("chat", "請計算 19 × 21？")?.task, .math)
        XCTAssertNil(TuningProfiles.route("chat","What is 3 + 2? Tell me a story."))
        XCTAssertNil(TuningProfiles.route("chat","What is an equation?"))
        XCTAssertNil(TuningProfiles.route("chat","3+2"))
        XCTAssertNil(TuningProfiles.route("chat","Translate '2 + 2' into French"))
        XCTAssertNil(TuningProfiles.route("chat","Can you flirt with me?"))
        XCTAssertNil(TuningProfiles.route("unknown","What is 5 + 2?"))
    }

    func testInterruptedOrEmptyEvidenceCannotBePromoted() {
        let model = fixture()
        var study = TuningExperiment(model:model,task:.math,baseline:.init(),search:.init(method:.random,budget:2,seed:42),
                                     seconds:60,tokens:512,trace:false)
        study.candidates.append(RuntimeTuning.preset(.balanced))
        study.finished = [1]
        study.finalist = 1
        for state in [TuningStatus.running,.paused,.failed,.completed] {
            study.status = state
            XCTAssertFalse(TuningProfiles.canPromote(study,model:model,candidate:1))
            XCTAssertFalse(TuningProfiles.canPromote(study,model:model,candidate:0))
        }
        XCTAssertThrowsError(try TuningProfiles.promote(study,model:model,candidate:1))
        XCTAssertFalse(TuningProfiles.canRollback(model))
    }

    func testRollbackRestoresPreviousTaskWithoutErasingUnrelatedProfiles() throws {
        var ledger = TuningProfiles.Ledger()
        let initial = UUID(), second = UUID(), alternate = UUID()
        ledger.activate(initial,task:.math)
        ledger.activate(second,task:.spoken)
        ledger.activate(alternate,task:.math)
        XCTAssertEqual(ledger.current(.math),alternate)
        try ledger.rollback()
        XCTAssertEqual(ledger.current(.math),initial)
        XCTAssertEqual(ledger.current(.spoken),second)
        try ledger.rollback()
        XCTAssertNil(ledger.current(.spoken))
        try ledger.rollback()
        XCTAssertNil(ledger.current(.math))
        XCTAssertThrowsError(try ledger.rollback())
    }
}
