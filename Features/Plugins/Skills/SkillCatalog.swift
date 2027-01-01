import UIKit

/// What a skill is for. Sets the filter it answers to and the colour of its mark.
enum SkillKind:String,CaseIterable {
    case writing, learning, work, languages, everyday, design, marketing, code, research, documents, connected

    var title:String {
        switch self {
        case .writing: L10n.string("common.plugin_rooms.writing",table:.common)
        case .learning: L10n.string("common.plugin_rooms.learning",table:.common)
        case .work: L10n.string("Work",table:.common)
        case .languages: L10n.string("common.plugin_rooms.languages",table:.common)
        case .everyday: L10n.string("common.plugin_rooms.everyday_life",table:.common)
        case .design: L10n.string("Design",table:.common)
        case .marketing: L10n.string("Marketing",table:.common)
        case .code: L10n.string("common.plugin_rooms.development",table:.common)
        case .research: L10n.string("Research",table:.common)
        case .documents: L10n.string("Documents",table:.common)
        case .connected: L10n.string("Connected apps",table:.common)
        }
    }
    var pigment:TideTheme.Pigment {
        let choice:TideTheme.AccentChoice = switch self {
        case .writing: .iris
        case .learning: .saffron
        case .work: .cobalt
        case .languages: .lagoon
        case .everyday: .jade
        case .design: .berry
        case .marketing: .poppy
        case .code: .slate
        case .research: .lagoon
        case .documents: .cobalt
        case .connected: .slate
        }
        return choice.pigment
    }
}

/// The app installs only the reviewed instruction document and never runs a
/// downloaded script. Every publisher is pinned to one immutable commit.
struct SkillSource {
    struct Publisher {
        let name:String, repository:String, commit:String, folder:String
        /// The licence its repository or skill states. Nil when it states none.
        var license:String? = nil
        /// How the account service reads the document.
        var format = "auto"
    }
    let slug:String, name:String, symbol:String, kind:SkillKind, publisher:Publisher
    /// The folder, where it differs from the name inside the document.
    var folder:String? = nil
    var blurb:String? = nil
    /// Works from its instructions alone, without a terminal or another service.
    var standsAlone = true
    var popular = false

    var author:String { publisher.name }
    var credit:String { publisher.license.map { L10n.format("By %@, %@ license",table:.common,author,$0) } ?? L10n.format("By %@",table:.common,author) }
    var format:String { publisher.format }
    var path:String { publisher.repository + "/" + publisher.commit + "/" + publisher.folder + (folder ?? slug) + "/SKILL.md" }
    var webURL:URL {
        var parts = path.components(separatedBy:"/")
        parts.insert("blob",at:2)
        return URL(string:"https://github.com/" + parts.joined(separator:"/"))!
    }

    func fetch() async throws -> String {
        let url = URL(string:"https://raw.githubusercontent.com/" + path)!
        var request = URLRequest(url:url,timeoutInterval:20)
        request.httpShouldHandleCookies = false
        let (data,response) = try await URLSession.guarded.data(for:request)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 65535,
              let body = String(data:data,encoding:.utf8), body.hasPrefix("---"),
              Self.name(in:body,fallback:"") == slug else {
            throw ChatFault(status:0,message:L10n.string("errors.plugin_rooms.couldn_t_verify_this_skill",table:.errors))
        }
        return body
    }
    static func name(in body:String,fallback:String) -> String { SkillRouter.field("name",in:body) ?? fallback }

    // MARK: Publishers

    private static let openAI = Publisher(name:"OpenAI",repository:"openai/skills",commit:"49f948faa9258a0c61caceaf225e179651397431",folder:"skills/.curated/",format:"codex")
    private static let anthropic = Publisher(name:"Anthropic",repository:"anthropics/skills",commit:"c82f95bc9d46711013adb11f692bcd915f559ce0",folder:"skills/",format:"claude")
    private static let pocock = Publisher(name:"Matt Pocock",repository:"mattpocock/skills",commit:"6634aff3416b6cd9cc6ac825ab68349096ff35eb",folder:"skills/",license:"MIT")
    private static let superpowers = Publisher(name:"Superpowers",repository:"obra/superpowers",commit:"522986dabe61efd8bee711a6ffe30df679cf6195",folder:"skills/",license:"MIT")
    private static let vercel = Publisher(name:"Vercel",repository:"vercel-labs/agent-skills",commit:"18e8440f8e9eebe072fe1617bf19af957e942a97",folder:"skills/",license:"MIT")
    private static let haines = Publisher(name:"Corey Haines",repository:"coreyhaines31/marketingskills",commit:"52e78c716af775e50b80f72025413872aa0b09b5",folder:"skills/",license:"MIT")
    private static let supabase = Publisher(name:"Supabase",repository:"supabase/agent-skills",commit:"c9be0e931b7930f7d02126d04774d904c381e7d7",folder:"skills/",license:"MIT")
    private static let kowalski = Publisher(name:"Emil Kowalski",repository:"emilkowalski/skills",commit:"82d613b20ae1ef6e8c1951232d8f8edabf784f95",folder:"skills/",license:"MIT")
    private static let taste = Publisher(name:"Leonxlnx",repository:"leonxlnx/taste-skill",commit:"bada7b70eb0c0f0d59ebfeac5c3022d54646b0eb",folder:"skills/",license:"MIT")

    // MARK: Shelf

    static let catalog:[SkillSource] = {
        func blurb(_ text:String) -> String { L10n.string(text,table:.common) }
        func whole(_ slug:String,_ name:String,_ symbol:String,_ kind:SkillKind,_ from:Publisher,_ text:String,folder:String? = nil,popular:Bool = false) -> SkillSource {
            SkillSource(slug:slug,name:name,symbol:symbol,kind:kind,publisher:from,folder:folder,blurb:blurb(text),popular:popular)
        }
        func tool(_ slug:String,_ name:String,_ symbol:String,_ kind:SkillKind,_ from:Publisher) -> SkillSource {
            SkillSource(slug:slug,name:name,symbol:symbol,kind:kind,publisher:from,standsAlone:false)
        }
        return [
            // On the skills.sh leaderboard, and useful in a plain conversation.
            whole("grilling","Grill Me","flame",.work,pocock,"Questions a plan until nothing is left to guess.",folder:"productivity/grilling",popular:true),
            whole("frontend-design","Frontend Design","paintbrush.pointed",.design,anthropic,"Picks a clear visual direction before any interface is built.",popular:true),
            whole("vercel-react-best-practices","React Best Practices","atom",.code,vercel,"Finds slow patterns in React and Next.js code.",folder:"react-best-practices",popular:true),
            whole("emil-design-eng","Design Engineering","cursorarrow.motionlines",.design,kowalski,"Polishes components and decides what should move.",popular:true),
            whole("brainstorming","Brainstorming","bubble.left.and.text.bubble.right",.work,superpowers,"Turns a rough idea into a design you can agree on.",popular:true),
            whole("copywriting","Copywriting","text.cursor",.marketing,haines,"Writes page copy and tests which promise should lead.",popular:true),
            whole("supabase-postgres-best-practices","Postgres Best Practices","cylinder.split.1x2",.code,supabase,"Checks schemas, indexes and queries for Postgres.",popular:true),

            whole("doc-coauthoring","Document Co-authoring","doc.append",.writing,anthropic,"Works through a proposal or spec with you, section by section."),
            whole("copy-editing","Copy Editing","scissors",.writing,haines,"Tightens existing copy without rewriting your voice."),
            whole("taste-copywriting","Plain Copy","text.quote",.writing,taste,"Strips clichés out of interface and page text."),
            whole("internal-comms","Internal Communications","megaphone",.writing,anthropic,"Drafts updates, newsletters and incident notes for a team."),

            whole("to-questionnaire","Questionnaire","list.clipboard",.work,pocock,"Turns a decision you can’t make alone into questions for someone else.",folder:"productivity/to-questionnaire"),
            whole("writing-plans","Implementation Plan","map",.work,superpowers,"Breaks a finished spec into small steps that can be checked."),

            whole("cold-email","Cold Email","paperplane",.marketing,haines,"Writes first messages that give a reason to reply."),
            whole("pricing","Pricing","tag",.marketing,haines,"Works out tiers, what to charge and how to raise it."),
            whole("content-strategy","Content Strategy","newspaper",.marketing,haines,"Chooses topics worth writing about and their order."),
            whole("marketing-psychology","Buyer Psychology","brain",.marketing,haines,"Explains why people buy, and which tactics are honest."),
            whole("launch","Launch Plan","flag.checkered",.marketing,haines,"Plans a release from beta to announcement."),
            whole("seo-audit","SEO Audit","magnifyingglass",.marketing,haines,"Diagnoses why a page doesn’t rank."),
            whole("social","Social Posts","text.bubble",.marketing,haines,"Suits a post to the network it’s for."),
            whole("customer-research","Customer Research","person.2",.research,haines,"Finds what interviews and reviews really support."),

            whole("animation-vocabulary","Animation Vocabulary","waveform.path",.design,kowalski,"Gives the exact term for a motion you can only describe."),
            whole("apple-design","Fluid Interfaces","hand.draw",.design,kowalski,"Applies Apple’s ideas about gestures and springs."),
            tool("figma","Figma","square.grid.2x2",.design,openAI),
            tool("figma-create-new-file","New Figma File","plus.square.on.square",.design,openAI),
            tool("theme-factory","Theme Factory","swatchpalette",.design,anthropic),
            tool("brand-guidelines","Brand Guidelines","seal",.design,anthropic),
            tool("web-artifacts-builder","Web Artifacts","macwindow",.design,anthropic),
            tool("slack-gif-creator","Slack GIFs","photo.stack",.design,anthropic),

            whole("systematic-debugging","Systematic Debugging","ladybug",.code,superpowers,"Finds the cause of a bug before changing anything."),
            whole("test-driven-development","Test-Driven Development","testtube.2",.code,superpowers,"Writes the failing test first, then the code."),
            whole("codebase-design","Module Design","cube",.code,pocock,"Shapes modules with small interfaces and deep insides.",folder:"engineering/codebase-design"),
            tool("jupyter-notebook","Jupyter Notebook","book.pages",.code,openAI),
            tool("aspnet-core","ASP.NET Core","number",.code,openAI),
            tool("gh-address-comments","GitHub Review Comments","text.bubble",.code,openAI),
            tool("gh-fix-ci","GitHub CI","checkmark.seal",.code,openAI),
            tool("yeet","GitHub Pull Requests","arrow.triangle.pull",.code,openAI),
            tool("migrate-to-codex","Migrate to Codex","arrow.right.arrow.left",.code,openAI),
            tool("sentry","Sentry","exclamationmark.triangle",.code,openAI),
            tool("playwright","Playwright","theatermasks",.code,openAI),
            tool("webapp-testing","Web App Testing","safari",.code,anthropic),
            tool("screenshot","Screenshots","camera.viewfinder",.code,openAI),
            tool("cloudflare-deploy","Cloudflare Deployment","cloud",.code,openAI),
            tool("netlify-deploy","Netlify Deployment","icloud.and.arrow.up",.code,openAI),
            tool("vercel-deploy","Vercel Deployment","triangle",.code,openAI),
            tool("security-best-practices","Security Best Practices","lock.shield",.code,openAI),
            tool("security-ownership-map","Security Ownership Map","person.badge.key",.code,openAI),
            tool("security-threat-model","Security Threat Model","shield.lefthalf.filled",.code,openAI),

            tool("pdf","PDF","doc.richtext",.documents,openAI),
            tool("docx","Word Documents","doc.text",.documents,anthropic),
            tool("xlsx","Excel Spreadsheets","tablecells",.documents,anthropic),
            tool("transcribe","Transcribe","waveform",.documents,openAI),
            tool("speech","Text to Speech","speaker.wave.2",.documents,openAI),
            tool("academy-guide","Academy Guide","graduationcap",.learning,anthropic),
            tool("define-goal","Define a Goal","target",.work,openAI),
            tool("linear","Linear","circle.lefthalf.filled",.connected,openAI),
            tool("notion-knowledge-capture","Notion Knowledge Capture","tray.and.arrow.down",.connected,openAI),
            tool("notion-meeting-intelligence","Notion Meeting Intelligence","person.3",.connected,openAI),
            tool("notion-research-documentation","Notion Research","text.magnifyingglass",.connected,openAI),
            tool("notion-spec-to-implementation","Notion Spec to Implementation","list.bullet.indent",.connected,openAI)
        ]
    }()
}
