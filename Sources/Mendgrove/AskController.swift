import SwiftUI
import MendgroveCore

struct AskLaunch {
    var question = ""
    var page:Int?
    var submit = false
    var draft = false
    var report:AskScope?
}

struct AskTurn: Identifiable {
    let answer:RecordAnswer
    var id:UUID { answer.id }
    var reading:AskReading?
    var via:String?
    var message:String?
    var historyTitle:String { String(answer.question.prefix(58)) + (answer.question.count > 58 ? "…" : "") }
}

struct AskHistory {
    let revision:UUID
    var scope = AskScope()
    var turns:[AskTurn] = []
    var selected:UUID?
    var question = ""
    var windowPage:Int?
}

struct ServerChoice:Equatable {
    let provider:ModelProvider
    let model:String
}

@MainActor @Observable
final class AskController {
    enum Work: Equatable {
        case idle
        case searching(String)
        case reviewing(UUID,ServerChoice)
        case reading(UUID)
    }
    var owner:UUID?
    var revision:UUID?
    var scope = AskScope()
    var windowPage:Int?
    var question = "" {
        didSet {
            if switchTarget != nil && question != oldValue { switchTarget = nil; error = nil }
        }
    }
    private(set) var work = Work.idle
    var turns = [AskTurn]()
    var selected:UUID?
    var error:String?
    var switchTarget:Person?
    var buttonToken = UUID()
    var server:ServerChoice? {
        didSet { if server != oldValue { stop() } }
    }
    var reviewing:UUID? {
        if case let .reviewing(id, _) = work { return id }
        return nil
    }
    var searching:Bool {
        if case .searching = work { return true }
        return false
    }
    var appleIssue:String?
    var checking = true
    var history:WorkingDrafts?
    @ObservationIgnored private var operation:Task<Void,Never>?
    @ObservationIgnored private var token = UUID()

    var current:AskTurn? { turns.first { $0.id == selected } }
    var busy:Bool { work != .idle }
    var canSubmit:Bool { !question.trim.isEmpty && question.count <= 600 && !busy }
    var scoped:Bool { !scope.isProfile }

    func load(_ app:Session) {
        guard owner == nil else { return }
        owner = app.person.id
        revision = app.index.id
        history = app.drafts
        let launch = app.askLaunch
        let requested = launch?.report ?? AskScope(records:app.assistantSources,page:launch?.page)
        if launch == nil && requested.isProfile,
           let copy = history?.queries[app.person.id],copy.revision == app.index.id {
            turns = copy.turns
            selected = copy.selected
            question = copy.question
            scope = copy.scope
            windowPage = copy.windowPage
        } else {
            windowPage = launch?.page
            scope = requested
            question = launch?.question ?? ""
        }
        if launch?.submit == true && !question.trim.isEmpty { send(app) }
    }
    func refreshCapability() async {
        let issue = await Task.detached(priority:.utility) { LocalWriter.appleUnavailable }.value
        if !Task.isCancelled { appleIssue = issue;checking = false }
    }
    func leave() {
        stop()
        if let owner,let revision {
            history?.queries[owner] = AskHistory(revision:revision,scope:scope,turns:turns,selected:selected,
                                               question:question,windowPage:windowPage)
        }
        server = nil
    }
    func changed(_ app:Session) {
        guard owner != nil,revision != app.index.id else { return }
        stop()
        if let owner { history?.queries[owner] = nil }
        turns = []
        selected = nil
        switchTarget = nil
        if owner != app.person.id { question = ""; server = nil; return }
        revision = app.index.id
        if !scope.records.allSatisfy({ app.index.byID[$0] != nil }) {
            error = "The selected record is unavailable. Choose another source or start over."
        } else { error = "Records changed. Ask again to use the updated information." }
    }
    func reset(scope selectedScope:AskScope = AskScope()) {
        stop()
        scope = selectedScope
        if scope.isProfile { windowPage = nil }
        question = ""
        turns = []
        selected = nil
        error = nil
        switchTarget = nil
        buttonToken = UUID()
    }
    func select(_ id:UUID) {
        stop()
        question = ""
        error = nil
        selected = id
        switchTarget = nil
        buttonToken = UUID()
    }
    func stop() {
        if case let .searching(pending) = work, question.isEmpty { question = pending }
        token = UUID()
        operation?.cancel()
        operation = nil
        work = .idle
    }
    func review(_ id:UUID) {
        guard !busy, let server, current?.id == id, current?.answer.input != nil else { return }
        stop()
        work = .reviewing(id,server)
    }
    func dismissReview() {
        if reviewing != nil { stop() }
    }
    private func finish(_ ticket:UUID) {
        guard token == ticket else { return }
        if case let .searching(pending) = work, question.isEmpty { question = pending }
        work = .idle
        operation = nil
    }
    func send(_ app:Session, text:String? = nil) {
        guard !busy else { return }
        if let text { question = text }
        guard canSubmit, owner == app.person.id, revision == app.index.id else { return }
        let input = question.trim
        error = nil
        switchTarget = nil
        let targets = Self.namedProfiles(in:input,people:app.library.active)
        if targets.count == 1,let other = targets.first,other.id != app.person.id,!Self.manyPeople(input) {
            switchTarget = other
            error = "You’re viewing \(app.person.firstName)’s records. Switch profiles before asking about \(other.firstName)."
            return
        }
        guard targets.count <= 1,!Self.manyPeople(input), !Self.mentionsSpouse(input) || targets.first?.id == owner else {
            error = "Ask about one person at a time. The selected profile is \(app.person.name)."
            return
        }
        let ask = scope
        let previous = current?.answer
        let localQuestion = targets.first == nil ? input : Self.profileQuestion(input,owner:app.person)
        let library = app.index, person = app.person.id, now = app.now
        let semantic = app.preferences?.bool(forKey:"askContextual") == true
        let auto = app.preferences?.bool(forKey:"askMatchesOnly") != true && server == nil
        stop()
        let ticket = token
        work = .searching(input)
        question = ""
        operation = Task {
            defer { finish(ticket) }
            do {
                let answer = try await AskRecords.answer(input,index:library,person:person,scope:ask,previous:previous,now:now,semantic:semantic,profileQuestion:localQuestion)
                guard !Task.isCancelled, token == ticket,answer.isCurrent(app.index,person:app.person.id) else { return }
                let turn = AskTurn(answer:answer)
                turns.insert(turn,at:0)
                if turns.count > 12 { turns.removeLast() }
                selected = turn.id
                work = .idle
                buttonToken = UUID()
                if answer.input != nil && auto {
                    if checking { await refreshCapability() }
                    guard !Task.isCancelled, ticket == token, current?.id == turn.id else { return }
                    if appleIssue == nil { generate(app,for:turn.id,using:nil) }
                }
            } catch is CancellationError {}
            catch {
                guard token == ticket else { return }
                self.error = error.localizedDescription
            }
        }
    }
    func generate(_ app:Session,for id:UUID,using choice:ServerChoice?) {
        let expected = choice.map { Work.reviewing(id,$0) } ?? .idle
        guard work == expected, choice == server, let turn = current, turn.id == id,
              turn.answer.isCurrent(app.index,person:app.person.id), let input = turn.answer.input else {
            if work == expected { dismissReview() }
            return
        }
        let provider = choice?.provider ?? .apple
        let name = choice?.model ?? ""
        stop()
        let ticket = token
        work = .reading(id)
        if let i = turns.firstIndex(where:{$0.id == id}) { turns[i].message = nil }
        operation = Task {
            defer { finish(ticket) }
            do {
                let output = try await AskWriter.read(input,provider:provider,model:name)
                guard !Task.isCancelled, ticket == token, let i = turns.firstIndex(where:{$0.id == id}),
                      turns[i].answer.isCurrent(app.index,person:app.person.id) else { return }
                turns[i].via = provider.rawValue + (name.isEmpty ? "" : " · "+name)
                turns[i].reading = output
                if output.points.isEmpty {
                    turns[i].message = "No generated sentence could be matched closely enough to a quote. Review the passages below."
                }
            } catch is CancellationError {}
            catch {
                guard token == ticket else { return }
                if let i = turns.firstIndex(where:{$0.id == id}) { turns[i].message = error.localizedDescription }
            }
        }
    }

    func switchProfile(_ app:Session) {
        guard let target = switchTarget,app.library.active.contains(where:{ $0.id == target.id }),
              owner == app.person.id,!busy,!app.saving else { return }
        let typed = question
        question = ""
        error = nil
        switchTarget = nil
        app.choose(target.id,page:.assistant,question:typed)
    }

    /// A named relative is a reason to show the profile switcher. Never
    /// silently run the question on a different person's records.
    private static func normalized(_ question:String) -> String {
        " "+question.keyForm.replacingOccurrences(of:"’",with:"'")
            .split(whereSeparator:{!$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-"}).joined(separator:" ")+" "
    }
    static func mentionsSpouse(_ question:String) -> Bool {
        let text = normalized(question)
        return ["wife","husband","spouse"].contains { text.contains(" my "+$0+" ") || text.contains(" my "+$0+"'s ") }
    }
    static func namedProfiles(in question:String,people:[Person]) -> [Person] {
        let text = normalized(question)
        let spouse = mentionsSpouse(question)
        var matches = [Person]()
        for p in people where !p.archived {
            if spouse && ["spouse","wife","husband"].contains(p.relationship.keyForm) { matches.append(p); continue }
            for phrase in [p.name,p.firstName] {
                let name = normalized(phrase).trim
                if name.count >= 2, [" "+name+"'s "," for "+name+" "," about "+name+" "," did "+name+" "," does "+name+" ",
                                     " was "+name+" "," has "+name+" "," is "+name+" "," show "+name+" "].contains(where:text.contains) {
                    matches.append(p)
                    break
                }
            }
        }
        return matches
    }
    static func profileQuestion(_ question:String,owner:Person) -> String {
        let names = [owner.name,owner.firstName]+(["spouse","wife","husband"].contains(owner.relationship.keyForm) ?
                    ["my wife","my husband","my spouse"] : [])
        var result = question
        for name in names where name.trim.count >= 2 {
            let pattern = NSRegularExpression.escapedPattern(for:name.trim)
            result = result.replacingOccurrences(of:"(?i)(?<![\\p{L}\\p{N}])"+pattern+"['’]s\\b",with:"my",options:.regularExpression)
            result = result.replacingOccurrences(of:"(?i)\\b(?:for|about)\\s+"+pattern+"\\b",with:"",options:.regularExpression)
        }
        return result.trim.isEmpty ? question : result
    }

    static func manyPeople(_ question:String) -> Bool {
        let text = normalized(question)
        let phrases = ["my kids","my children","all profiles","across profiles","everyone in","the whole family","whole household",
                       "every family member","all family members","my child's","my son's","my daughter's","my child","my son","my daughter","my kids'","both of us"]
        return phrases.contains { text.contains(" "+$0+" ") }
    }
}
