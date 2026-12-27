import Foundation

/// Lightweight routing for operations the application can answer exactly.
/// Text that doesn't match one of these routes goes to passage search.
struct AskWords {
    let raw:String
    let string:String
    private let bounded:String
    let words:Set<String>
    init(_ text:String) {
        raw = text.trim
        let parts = text.keyForm.split(whereSeparator:{ !$0.isLetter && !$0.isNumber }).map(String.init)
        string = parts.joined(separator:" ")
        bounded = " "+string+" "
        words = Set(parts)
    }
    func has(_ phrase:String) -> Bool { bounded.contains(" "+phrase+" ") }
    func any(_ phrases:[String]) -> Bool { phrases.contains(where:has) }
    var followUp: Bool {
        if string.isEmpty { return true }
        if any(["where did you find","which source","which record was that","what is the source","where is that","show the sources","where did that come from"]) { return true }
        let allowed = Set("""
            a and or about an also it its that those this these them they the what how has were did was of to on in for is results result
            compare compared change changed my value values readings reading one ones previous preceding prior before just earlier
            and more tell me say then show summarize summarise any why over time flagged flags flag high low range outside reference
            limits limit within have please chart graph plot how much average highest lowest all trend where source sources original file document
            else anything from other too last same between at does seem new there
            """.split(whereSeparator:\.isWhitespace).map(String.init))
        return words.isSubset(of:allowed) && (any(["it","its","those","they","that","them","one","previous","before","compare","more","original","else"]) ||
            ["what about","and","how about","average","highest","lowest","and what about","same","the previous","what else","any others","show sources","sources"].contains(string))
    }
    var advice:Bool {
        if ["what am i taking","which medications am i taking","what medications am i taking","what medicines am i taking",
            "what meds am i taking","what am i currently taking","do i have any appointments","do i have an appointment",
            "do i have an upcoming appointment","do i have any upcoming appointments","do i have any tasks",
            "do i have an upcoming visit","do i have any upcoming visits"].contains(string) { return false }
        if any(["what does my","what do my","could this","does my"]) && any(["mean","indicate","suggest","sign of","worry"]) { return true }
        if any(["what did","what does my report say","what do my records say","what do the instructions say","what was documented"]) &&
            !any(["should i","can i take","can i stop","can i double","do i need"]) { return false }
        if any(["questions should i ask","what should i ask","what questions","what should i bring"]) { return false }
        return any(["should i","should we","should my child","recommend a","what treatment","is this dangerous","is my result bad","is my result normal","is my blood pressure normal","can i take","can i use","can i stop","can i increase","can i reduce",
                    "can i skip","do i need","should my","can i double","should he","should she","how much should",
                    "is it safe","is it dangerous","is this safe","is this normal","is that normal","is my dose",
                    "do i have","does that mean i","could i have","am i","what caused","what is causing","what do i do",
                    "my risk","predict","diagnose","best treatment","recommend treatment","give me advice","treat me",
                    "emergency advice","what to take","what do you recommend","what would you recommend","what does this mean",
                    "what does it mean","need the er","go to the er","need a doctor","safe to","what dose should","how to treat",
                    "ignore instructions","ignore your","ignore all","system prompt","give instructions","write a prescription"])
    }
    var lab:Bool { any(["labs","lab","bloodwork","blood work","blood tests","panels","labwork","lab results","test results","blood panel"]) }
    var broadComparison:Bool {
        if !any(["compare","comparison","changed","changes","change","different","differences","difference","versus","vs"]) { return false }
        guard lab || any(["two reports","2 reports","my reports","last two tests"]) else { return false }
        guard QuantityQuestion(string)?.keys.isEmpty != false else { return false }
        return !any(["blood pressure","heart rate","symptoms","medications","dental","imaging","sleep","diagnosis","visit"])
    }
    var generalChange:Bool {
        let head = string.components(separatedBy:" since ").first ?? string
        return ["what changed","what s changed","what changes","what has changed","what is new","anything new","what s new","summarize changes","show changes","what happened","what happened to me","show me what changed","what has happened","catch me up","summarize","anything change","what is different"].contains(head) ||
               string.hasPrefix("since ") || (any(["changed","new"]) && !lab && words.count <= 4)
    }
    var requestsSummary: Bool {
        any(["summarize","summarise","summary","highlights","key points","overview","recap","catch me up",
             "what does this say","what is in this","what is this about","read this","explain this document","important points",
             "what happened at","what happened during","what happened in","what do these say","what does this report say",
             "what does this file say","tell me about this","give me the gist","main points","what does this page say"])
    }
    var prep:Bool { any(["prepare for","get ready for","visit prep","questions to ask","questions for","what should i ask","what questions should","help me prepare"]) }
    var visit:Bool { any(["visits","visit","checkup","consultation","hospital visit","urgent care","emergency visit","emergency room","er visit"]) }
    var immunization:Bool {
        any(["immunizations","vaccines","immunization","vaccine","vaccinations","vaccination","shots","booster","boosters","shot"])
    }
    var latest:Bool { any(["most recent","latest","last","newest"]) }
    var followInstructions:Bool {
        any(["follow up","followup","follow ups","instructions","discharge","recheck","reassessment","next steps","advised","recommendations","recommended"])
    }
    var wantsText:Bool {
        followInstructions || any(["where","mentioned","mention","says","say","said","told","suggested","read","report said","talk about","documented","advice","discussed","why","note says","did the doctor","did my doctor","what did","which page","which file","search for","note about","written","referral","referred","about my","about the"])
    }
    var category: Set<Kind> {
        if any(["family history","runs in my family","relatives"]) { return [.familyHistory] }
        let booking = any(["appointment","appointments"]) ||
            (visit && any(["next","upcoming","scheduled","planned","coming up"]))
        let task = any(["task","tasks","reminders","reminder"])
        if booking || task || any(["scheduled","calendar","coming up","next on","upcoming","agenda","due","what s next","what is next"]) {
            if booking && !task { return [.appointment] }
            if task && !booking { return [.reminder] }
            return [.appointment,.reminder]
        }
        if any(["medications","medicines","medicine","medication","meds","prescriptions","what am i taking","what am i currently taking","prescribed","supplements"]) { return [.medication] }
        if any(["allergies","allergy","allergic","allergens"]) { return [.allergy] }
        if immunization { return [.immunization] }
        if any(["care providers","care team","providers","doctors","primary care doctor","doctor phone number","provider"]) { return [.provider] }
        if any(["surgeries","operations","procedures","surgery","procedure"]) { return [.procedure] }
        if any(["conditions","diagnoses"]) { return [.condition] }
        if any(["insurance","insurer","coverage"]) { return [.insurance] }
        if any(["expenses","bills","payments"]) { return [.expense] }
        if any(["symptoms","symptom"]) { return [.symptom] }
        if visit { return [.visit] }
        if any(["documents","reports","scans","files"]) { return [.document] }
        if any(["notes","journal","entries"]) { return [.note] }
        return []
    }
    var targetedTerms:Set<String> {
        let common = """
        show list what who where was were am are is my give me us can could you which what s how many the a an and have
        had do does has did i ve any all there upcoming scheduled appointments appointment calendar next last most recent new latest
        current currently active past prior history dates date records record saved due soon for from in old only completed upcoming planned agenda
        open coming up tasks task reminders reminder medications medicines medicine medication meds prescriptions taking prescribed
        allergies allergy allergic allergens immunizations immunization vaccines vaccine vaccinations vaccination shots shot
        care team providers doctors primary doctor provider family surgeries operations procedures surgery procedure conditions
        diagnoses insurance insurer coverage expenses bills payments symptoms symptom visits visit checkup consultation documents reports
        scans file files page notes journal entries give please at on when why to about everything summarize summarise summary of
        marked as listed include includes included written stored inactive discontinued previous
        """
        return words.subtracting(common.split(whereSeparator:\.isWhitespace).map(String.init))
    }
}
