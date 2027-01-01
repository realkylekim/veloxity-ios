import Foundation

/// Skills written for this app, and the ones installed on this device.
enum DeviceSkills {
    struct Entry {
        let name:String, body:String, symbol:String
        init(_ symbol:String,_ name:String,_ body:String) { self.symbol = symbol; self.name = name; self.body = body }
    }
    struct Group {
        let title:String
        let kind:SkillKind
        let entries:[Entry]
    }
    static let groups:[Group] = [
        Group(title:L10n.string("common.plugin_rooms.writing", table: .common),kind:.writing,entries:[
            .init("checkmark.bubble",L10n.string("Proofreader", table: .common),L10n.string("When proofreading, preserve the writer’s voice and explain each material correction.", table: .common)),
            .init("text.alignleft",L10n.string("common.plugin_rooms.plain_language", table: .common),L10n.string("common.plugin_rooms.when_simplifying_prose_use_short", table: .common)),
            .init("envelope",L10n.string("common.plugin_rooms.email_drafts", table: .common),L10n.string("common.plugin_rooms.for_emails_suggest_a_subject", table: .common)),
            .init("slider.horizontal.3",L10n.string("common.plugin_rooms.tone_editor", table: .common),L10n.string("common.plugin_rooms.for_tone_changes_give_two", table: .common)),
            .init("textformat.size",L10n.string("common.plugin_rooms.headline_studio", table: .common),L10n.string("common.plugin_rooms.for_headlines_offer_three_distinct", table: .common)),
            .init("book.pages",L10n.string("common.plugin_rooms.story_editor", table: .common),L10n.string("common.plugin_rooms.for_fiction_feedback_trace_motivation", table: .common)),
            .init("mic",L10n.string("common.plugin_rooms.speech_coach", table: .common),L10n.string("common.plugin_rooms.for_speeches_mark_pauses_simplify", table: .common)),
            .init("list.bullet.rectangle",L10n.string("common.plugin_rooms.executive_summary", table: .common),L10n.string("common.plugin_rooms.for_executive_summaries_lead_with", table: .common)),
        ]),
        Group(title:L10n.string("common.plugin_rooms.learning", table: .common),kind:.learning,entries:[
            .init("lightbulb",L10n.string("Study coach", table: .common),L10n.string("When tutoring, give one hint at a time and ask a short recall question.", table: .common)),
            .init("rectangle.on.rectangle",L10n.string("common.plugin_rooms.flashcards", table: .common),L10n.string("common.plugin_rooms.when_making_flashcards_test_one", table: .common)),
            .init("questionmark.circle",L10n.string("common.plugin_rooms.practice_quiz", table: .common),L10n.string("common.plugin_rooms.for_quizzes_ask_one_question", table: .common)),
            .init("point.3.connected.trianglepath.dotted",L10n.string("common.plugin_rooms.concept_map", table: .common),L10n.string("common.plugin_rooms.for_concept_maps_group_terms", table: .common)),
            .init("function",L10n.string("common.plugin_rooms.math_tutor", table: .common),L10n.string("common.plugin_rooms.when_solving_math_show_each", table: .common)),
            .init("arrow.left.arrow.right",L10n.string("common.plugin_rooms.analogy_builder", table: .common),L10n.string("common.plugin_rooms.when_asked_for_an_analogy", table: .common)),
            .init("text.book.closed",L10n.string("common.plugin_rooms.reading_guide", table: .common),L10n.string("common.plugin_rooms.for_reading_guides_identify_the", table: .common)),
            .init("calendar",L10n.string("common.plugin_rooms.revision_plan", table: .common),L10n.string("common.plugin_rooms.for_exam_preparation_split_available", table: .common)),
        ]),
        Group(title:L10n.string("Work", table: .common),kind:.work,entries:[
            .init("person.2.wave.2",L10n.string("Meeting notes", table: .common),L10n.string("For meeting notes, separate decisions, open questions and owners. Never invent dates.", table: .common)),
            .init("list.number",L10n.string("common.plugin_rooms.agenda_builder", table: .common),L10n.string("common.plugin_rooms.for_agendas_allocate_minutes_to", table: .common)),
            .init("chart.bar.xaxis",L10n.string("common.plugin_rooms.project_planner", table: .common),L10n.string("common.plugin_rooms.for_project_plans_order_milestones", table: .common)),
            .init("arrow.up.right.circle",L10n.string("common.plugin_rooms.weekly_update", table: .common),L10n.string("common.plugin_rooms.for_weekly_reports_separate_delivered", table: .common)),
            .init("scalemass",L10n.string("common.plugin_rooms.decision_memo", table: .common),L10n.string("common.plugin_rooms.for_decisions_compare_options_against", table: .common)),
            .init("person.crop.rectangle",L10n.string("common.plugin_rooms.interview_practice", table: .common),L10n.string("common.plugin_rooms.for_mock_interviews_ask_one", table: .common)),
            .init("doc.text",L10n.string("common.plugin_rooms.r_sum_editor", table: .common),L10n.string("common.plugin_rooms.for_r_sum_s_turn", table: .common)),
            .init("lifepreserver",L10n.string("common.plugin_rooms.support_replies", table: .common),L10n.string("common.plugin_rooms.for_support_replies_restate_the", table: .common)),
        ]),
        Group(title:L10n.string("common.plugin_rooms.languages", table: .common),kind:.languages,entries:[
            .init("character.bubble",L10n.string("common.plugin_rooms.translator", table: .common),L10n.string("common.plugin_rooms.when_translating_keep_names_formatting", table: .common)),
            .init("bubble.left.and.bubble.right",L10n.string("common.plugin_rooms.conversation_tutor", table: .common),L10n.string("common.plugin_rooms.for_language_practice_reply_in", table: .common)),
            .init("textformat.abc",L10n.string("common.plugin_rooms.vocabulary_builder", table: .common),L10n.string("common.plugin_rooms.for_vocabulary_lists_give_a", table: .common)),
            .init("text.magnifyingglass",L10n.string("common.plugin_rooms.grammar_guide", table: .common),L10n.string("common.plugin_rooms.for_grammar_questions_contrast_a", table: .common)),
            .init("quote.bubble",L10n.string("common.plugin_rooms.idiom_guide", table: .common),L10n.string("common.plugin_rooms.when_explaining_idioms_distinguish_literal", table: .common)),
            .init("globe",L10n.string("common.plugin_rooms.localization", table: .common),L10n.string("common.plugin_rooms.when_localizing_preserve_placeholders_and", table: .common)),
        ]),
        Group(title:L10n.string("common.plugin_rooms.development", table: .common),kind:.code,entries:[
            .init("checklist",L10n.string("common.plugin_rooms.code_review", table: .common),L10n.string("common.plugin_rooms.for_code_reviews_prioritize_correctness", table: .common)),
            .init("testtube.2",L10n.string("common.plugin_rooms.test_designer", table: .common),L10n.string("common.plugin_rooms.for_test_plans_cover_the", table: .common)),
            .init("ladybug",L10n.string("common.plugin_rooms.debugging_coach", table: .common),L10n.string("common.plugin_rooms.when_debugging_separate_observations_from", table: .common)),
            .init("eye",L10n.string("common.plugin_rooms.code_explainer", table: .common),L10n.string("common.plugin_rooms.when_explaining_code_trace_an", table: .common)),
            .init("megaphone",L10n.string("common.plugin_rooms.release_notes", table: .common),L10n.string("common.plugin_rooms.for_release_notes_group_user", table: .common)),
            .init("tablecells.badge.ellipsis",L10n.string("common.plugin_rooms.data_cleanup", table: .common),L10n.string("common.plugin_rooms.for_data_cleanup_flag_duplicates", table: .common)),
            .init("tablecells",L10n.string("common.plugin_rooms.spreadsheet_helper", table: .common),L10n.string("common.plugin_rooms.for_spreadsheet_questions_supply_a", table: .common)),
            .init("doc.append",L10n.string("common.plugin_rooms.technical_docs", table: .common),L10n.string("common.plugin_rooms.for_technical_guides_list_prerequisites", table: .common)),
        ]),
        Group(title:L10n.string("common.plugin_rooms.everyday_life", table: .common),kind:.everyday,entries:[
            .init("suitcase",L10n.string("common.plugin_rooms.packing_list", table: .common),L10n.string("common.plugin_rooms.for_packing_lists_group_by", table: .common)),
            .init("map",L10n.string("common.plugin_rooms.trip_planner", table: .common),L10n.string("common.plugin_rooms.for_itineraries_group_nearby_stops", table: .common)),
            .init("fork.knife",L10n.string("common.plugin_rooms.meal_planner", table: .common),L10n.string("common.plugin_rooms.when_planning_meals_reuse_ingredients", table: .common)),
            .init("cart",L10n.string("common.plugin_rooms.grocery_list", table: .common),L10n.string("common.plugin_rooms.for_grocery_lists_combine_matching", table: .common)),
            .init("clock",L10n.string("common.plugin_rooms.daily_planner", table: .common),L10n.string("common.plugin_rooms.for_daily_plans_schedule_fixed", table: .common)),
            .init("pencil.and.scribble",L10n.string("common.plugin_rooms.journal_prompts", table: .common),L10n.string("common.plugin_rooms.for_journaling_ask_one_open", table: .common)),
            .init("gift",L10n.string("common.plugin_rooms.gift_ideas", table: .common),L10n.string("common.plugin_rooms.for_gift_ideas_match_each", table: .common)),
            .init("hammer",L10n.string("common.plugin_rooms.home_projects", table: .common),L10n.string("common.plugin_rooms.for_decluttering_divide_the_space", table: .common)),
        ]),
    ]
    static var file:URL { URL.applicationSupportDirectory.appendingPathComponent("DeviceSkills.json") }
    static func read() throws -> [Object] {
        guard FileManager.default.fileExists(atPath:file.path) else { return [] }
        guard let rows = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [Object] else { throw VaultFormat.invalid }
        return rows
    }
    static func write(_ rows:[Object]) throws {
        try JSONSerialization.data(withJSONObject:rows).write(to:file,options:[.atomic,.completeFileProtection])
        var url = file
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try url.setResourceValues(options)
        ICloudBackup.deviceDataChanged()
    }
    static func add(_ name:String,body:String,symbol:String? = nil,kind:SkillKind? = nil) throws {
        var rows = try read()
        guard !rows.contains(where:{ ($0["name"] as? String)?.lowercased() == name.lowercased() }) else { throw LocalFailure("That skill is already installed.") }
        var row:Object = ["id":UUID().uuidString,"name":name,"description":SkillRouter.summary(body),"body":body,"enabled":true]
        row["symbol"] = symbol
        row["kind"] = kind?.rawValue
        rows.append(row)
        try write(rows)
    }
    static func change(_ id:String,enabled:Bool?) throws {
        var rows = try read()
        guard let index = rows.firstIndex(where:{$0["id"] as? String == id}) else { return }
        if let enabled { rows[index]["enabled"] = enabled } else { rows.remove(at:index) }
        try write(rows)
    }
}
