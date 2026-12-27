import Foundation

/// Whole-word, case- and accent-insensitive matching. These are retrieval
/// hints only. Neither expansions nor inferred labels are written into evidence.
struct PassageQuery {
    typealias Mask = UInt64

    struct Hit {
        var direct: Mask = 0
        var exact: Mask = 0
        var related: Mask = 0
        var adjacent = 0
        var quote = false
        var all: Mask { direct | related }
        var score: Int { direct.nonzeroBitCount * 9 + exact.nonzeroBitCount * 3 +
            (related & ~direct).nonzeroBitCount * 6 + min(6, adjacent * 3) }
    }

    private var lookup = [String: Mask]()
    private var literal = [String: Mask]()
    private var related = [String: Mask]()
    private var focus: Mask = 0, modality: Mask = 0, intent: Mask = 0
    private var multiple = false
    private var quoted: String?
    var summary: Bool
    var hasTerms: Bool { !lookup.isEmpty || quoted != nil }
    var prefersEarlier = false
    private var asksHistory = false, asksPlans = false, asksDuration = false
    private var asksWho = false, asksAboutQuestions = false
    private var asksWhen = false, asksWhere = false, asksWhy = false, asksChange = false

    init(_ question: String, summary: Bool) {
        self.summary = summary
        let text = String(question.prefix(2048)).keyForm
        let words = Self.words(text)
        asksHistory = words.contains { Self.familyTerms.contains($0) || $0 == "family" || $0 == "history" || $0 == "historical" }
        asksPlans = words.contains { Self.actionTerms.contains($0) }
        asksDuration = text.contains("how long") || text.contains("how often")
        asksWhen = words.contains("when")
        asksWho = words.contains("who") || words.contains("whom")
        asksAboutQuestions = text.contains("i ask") || text.contains("forgot") || words.contains("questions") || text.contains("i wonder")
        asksWhere = words.contains("where") || text.contains("which side")
        asksWhy = words.contains("why") || words.contains("reason")
        asksChange = words.contains { ["change","changed","changes","trend","improve","worsen"].contains($0) }
        multiple = words.contains("or") || words.contains("and") || words.contains("versus") || words.contains("vs")
        prefersEarlier = words.contains("earliest") || words.contains("oldest")
        let quotes = text.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
            .split(separator: "\"", omittingEmptySubsequences: false)
        if quotes.count >= 3, !quotes[1].isEmpty { quoted = String(quotes[1]) }

        Self.scan(words) { raw, term in
            if !asksAboutQuestions && term == "ask" { return }
            guard lookup.count < 36, !Self.stop.contains(raw), !Self.stop.contains(term),
                  !term.allSatisfy(\.isNumber) else { return }
            let bit = lookup[term] ?? (Mask(1) << lookup.count)
            lookup[term] = bit
            literal[raw] = bit
            if Self.modalities.contains(term) { modality |= bit }
            else if Self.intents.contains(term) { intent |= bit }
            else { focus |= bit }
            for word in Self.associations[term] ?? [] { related[word, default: 0] |= bit }
        }
        if text.contains("what next") || text.contains("do next") || text.contains("next step") {
            let bit = lookup["plan"] ?? (Mask(1) << lookup.count)
            lookup["plan"] = bit
            intent |= bit
            for word in Self.associations["plan"] ?? [] { related[word, default: 0] |= bit }
        }
    }

    func hit(_ source: String) -> Hit {
        guard !source.isEmpty, hasTerms else { return Hit() }
        let text = source.keyForm
        var hit = Hit()
        if let quoted { hit.quote = text.contains(quoted) }
        var last: Mask = 0
        Self.scan(Self.words(text)) { raw, term in
            if let bit = lookup[term] {
                if last << 1 == bit || bit << 1 == last { hit.adjacent += 1 }
                last = bit
                hit.direct |= bit
                if literal[raw] == bit { hit.exact |= bit }
            } else {
                last = 0
            }
            if let hint = related[term] { hit.related |= hint }
        }
        return hit
    }

    /// File-level modality can qualify a page but cannot supply a missing
    /// finding. Keep general descriptors from drowning out a drug/test name.
    func contextOnly(_ hit: Hit) -> Mask { hit.direct & modality }

    func score(body: Hit, heading: Hit, title: Hit, context: Mask) -> Int? {
        let local = body.all | heading.all
        let matched = local | title.all | context
        let quote = body.quote || heading.quote || title.quote
        if !summary {
            if quoted != nil && !quote { return nil }
            if modality != 0 && matched & modality == 0 { return nil }
            for topic in ["allergy","medication","familyhistory","left","right"] {
                if let bit = lookup[topic], !multiple, matched & bit == 0 { return nil }
            }
            if focus != 0 {
                let count = focus.nonzeroBitCount
                let minimum = multiple ? 1 : min(count, max(2, (count * 2 + 2) / 3))
                guard (matched & focus).nonzeroBitCount >= minimum else { return nil }
            } else if modality == 0 && !quote && matched & intent == 0 { return nil }
        }
        // Each concept contributes once per section. Repeated headers and
        // duplicate strings do not overwhelm a concise, direct quote.
        let headings = heading.direct & ~body.direct
        let titles = title.direct & ~(body.direct | heading.direct)
        var value = body.score + headings.nonzeroBitCount * 7 + titles.nonzeroBitCount * 5
        value += ((heading.related | title.related) & ~body.all).nonzeroBitCount * 3
        value += (matched & intent).nonzeroBitCount * 3
        if local & focus != 0 { value += 6 }
        if quote { value += 16 }
        return summary ? min(value, 22) : value
    }

    /// Rank statements that actually address the request above incidental
    /// mentions. Keep qualifiers in the returned text, even when downranking.
    func adjustment(_ key: String, kind: Kind) -> Int? {
        guard !summary, quoted == nil else { return 0 }
        guard asksHistory || kind != .familyHistory else { return nil }
        let words = Self.words(key)
        if key.last == "?", !key.dropLast().contains(where: { ".!".contains($0) }) { return nil }
        // Check word pairs in a single pass. Repeated localized substring
        // searches are expensive when a common title matches every note.
        var previous = ""
        var history = false, unavailable = false, logistics = false, planned = false
        var openQuestion = false, provider = false
        for word in words {
            if !asksHistory && (Self.familyTerms.contains(word) || (previous == "family" && word == "history")) {
                return nil
            }
            switch word {
            case "historical","prior","previous": history = true
            case "of" where previous == "history": history = true
            case "pending": unavailable = true
            case "dr","doctor","physician","nurse","surgeon","dentist","specialist": provider = true
            case "what","where","when","how","which","who","why":
                if previous == "asked" || previous == "wondered" || previous == "wondering" { openQuestion = true }
            case "forgot","unsure","unclear": openQuestion = true
            case "discussed","recorded","available","documented": if previous == "not" { unavailable = true }
            case "by" where previous == "processed": logistics = true
            case "received" where previous == "specimen" || previous == "sample": logistics = true
            case "date" where previous == "collection": logistics = true
            case "scheduled","ordered": planned = true
            case "evaluate" where previous == "to": planned = true
            case "collected" where previous == "specimen": planned = true
            default: break
            }
            previous = word
        }
        var quality = 0
        if !asksHistory && history { quality -= 5 }
        if unavailable { quality -= 7 }
        if logistics { quality -= 4 }
        // A later note can repeat a question without answering it. Keep it
        // available, but give the response priority when both match.
        if openQuestion && !asksAboutQuestions { quality -= 8 }
        if asksWho && provider { quality += 4 }
        if asksWhere && words.contains(where: Self.locationTerms.contains) { quality += 4 }
        if asksWhy && (key.contains("because") || key.contains("due to") || key.contains("reason")) { quality += 4 }
        if asksChange && words.contains(where: Self.changeTerms.contains) { quality += 4 }
        if asksWhen && words.contains(where: Self.dateTerms.contains) { quality += 4 }
        if !asksPlans && planned { quality -= 7 }
        if asksPlans || asksDuration {
            let specific = words.contains(where: Self.timingTerms.contains)
            if asksDuration && !specific { return nil }
            if specific { quality += 4 }
        }
        return quality
    }

    private static let familyTerms: Set<String> = [
        "relatives","sibling","brother","sister","mother","father","maternal","paternal","grandmother","grandfather"
    ]
    private static let actionTerms: Set<String> = [
        "recommend","recommended","recommendations","suggest","suggested","follow","followup","next","plan","ordered",
        "repeat","schedule","scheduled","appointment","advised","when"
    ]
    private static let timingTerms: Set<String> = [
        "minute","minutes","hour","hours","day","days","week","weeks","month","months","year","years","daily",
        "nightly","weekly","monthly","annually","tomorrow","indefinitely","until","immediately","bid","tid","prn"
    ]
    private static let locationTerms: Set<String> = [
        "left","right","bilateral","both","near","above","below","behind","anterior","posterior","lateral",
        "medial","lower","upper","proximal","distal","location","located","center","inside","outside"
    ]
    private static let dateTerms: Set<String> = [
        "today","yesterday","childhood","infancy","adolescence","morning","evening","night","spring","summer","fall","winter",
        "january","february","march","april","may","june","july","august","september","october","november","december",
        "monday","tuesday","wednesday","thursday","friday","saturday","sunday"
    ]
    private static let changeTerms: Set<String> = [
        "change","changed","improved","improving","resolved","increased","decreased","stable","unchanged","worsened",
        "worsening","reduced","better","worse","more","less","greater","smaller"
    ]

    private static func words(_ text: String) -> [String] {
        if text.utf8.allSatisfy({ $0 < 128 }) {
            return text.utf8.split(whereSeparator: { !(97...122).contains($0) && !(48...57).contains($0) })
                .map { String(decoding: $0, as: UTF8.self) }
        }
        return text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    // Fold multiword terms before scoring. For instance, “hemoglobin A1c”
    // should not satisfy a search for the separate hemoglobin test.
    private static func scan(_ words: [String], _ consume: (String, String) -> Void) {
        var i = 0
        while i < words.count {
            let raw = words[i]
            i += 1
            if let phrases = prefixes[raw], let match = phrases.first(where: { item in
                item.tail.count <= words.count - i && words[i...].starts(with: item.tail)
            }) {
                i += match.tail.count
                consume(match.raw, match.key)
            } else {
                let term: String
                if let mapped = synonyms[raw] { term = mapped }
                else if raw.utf8.count > 3, raw.last == "s", !raw.hasSuffix("ss"), !raw.hasSuffix("is"), !raw.hasSuffix("us") {
                    let singular = String(raw.dropLast())
                    term = synonyms[singular] ?? singular
                } else { term = raw }
                consume(raw, term)
            }
        }
    }

    private typealias Phrase = (raw: String, tail: [String], key: String)
    private static let prefixes: [String: [Phrase]] = {
        let entries = [
            "a1c": ["hemoglobin a1c","haemoglobin a1c","hb a1c","hgb a1c","glycated hemoglobin","a 1 c"],
            "ldl": ["low density lipoprotein","bad cholesterol","ldl cholesterol","ldl c"],
            "hdl": ["high density lipoprotein","good cholesterol","hdl cholesterol","hdl c"],
            "glucose": ["blood glucose","blood sugar","blood sugars"],
            "wbc": ["white blood cell count","white blood cells","white blood cell","white count"],
            "rbc": ["red blood cell count","red blood cells","red blood cell"],
            "egfr": ["estimated glomerular filtration rate","glomerular filtration rate","e gfr"],
            "crp": ["c reactive protein"], "tsh": ["thyroid stimulating hormone"],
            "cbc": ["complete blood count","full blood count"], "cmp": ["comprehensive metabolic panel"],
            "bp": ["blood pressure"], "heartrate": ["heart rate","pulse rate"],
            "hrv": ["heart rate variability"],
            "spo2": ["oxygen saturation","blood oxygen","spo 2"],
            "b12": ["vitamin b12","vitamin b 12","b 12"],
            "vitd": ["vitamin d","vit d","vitamin d3","vit d3"],
            "followup": ["follow up","follow ups","check back"], "familyhistory": ["family history"],
            "provider": ["family doctor","family physician","family medicine","internal medicine","sports medicine"],
            "ct": ["cat scan","computed tomography","ct scan"],
            "mri": ["magnetic resonance imaging","mr imaging","mri scan"],
            "xray": ["x ray","x rays"], "ef": ["ejection fraction"], "apnea": ["sleep apnea","sleep apnoea"]
        ]
        var result = [String: [Phrase]]()
        for (key, names) in entries {
            for name in names {
                let words = name.split(separator: " ").map(String.init)
                result[words[0], default: []].append((name, Array(words.dropFirst()), key))
            }
        }
        return result.mapValues { $0.sorted { $0.tail.count > $1.tail.count } }
    }()

    private static let synonyms: [String: String] = {
        let groups = [
            "a1c hba1c hgba1c", "egfr gfr", "hemoglobin haemoglobin hgb", "hematocrit haematocrit hct",
            "platelet platelets plt", "ldl ldlc", "hdl hdlc", "cholesterol chol",
            "creatinine creat", "heartrate pulse", "ef lvef", "ecg ekg electrocardiogram",
            "ultrasound sonogram ultrasonography", "radiograph xray xrays",
            "kidney renal kidneys", "liver hepatic", "lung lungs pulmonary", "heart cardiac",
            "abdomen abdominal", "brain cerebral", "esophagus oesophagus",
            "surgery surgeries surgical", "biopsy biopsies", "fracture fractures fractured",
            "allergy allergies allergic allergen allergens", "immunization immunisation vaccine vaccination vaccines",
            "medication medicine medicines medications meds drug drugs prescription prescriptions",
            "dose doses dosage dosing", "diabetes diabetic", "diagnosis diagnoses diagnosed",
            "followup followups recheck", "plan planned planning", "recommend recommends recommended recommendation recommendations",
            "suggest suggested suggestion suggestions", "impression conclusion conclusions impressions",
            "finding findings found", "treatment treated treating", "therapy therapies", "symptom symptoms",
            "abnormal abnormality abnormalities", "lab laboratory labs bloodwork", "scan imaging scans",
            "appointment appointments scheduled schedule", "provider physician doctor clinician dr doctors",
            "prescribe prescribed prescribing", "taken taking take", "show showed shown shows",
            "indicate indicated indicates", "mention mentions mentioned", "result results", "history histories",
            "change changed changes", "discuss discussed discussion", "note notes noted", "test tested testing tests",
            "measurement measured measurements", "cause causing caused", "start started starting begin began begins onset",
            "appear appeared appearing", "cancel cancelled canceled cancelling canceling",
            "ask asked asking asks", "bring brings bringing brought", "referral referrals referred refer referring"
        ]
        var result = [String:String]()
        for group in groups {
            let words = group.split(separator: " ").map(String.init)
            for word in words { result[word] = words.first }
        }
        return result
    }()

    // Related wording is ranked below a direct match. Avoid expanding a
    // specific analyte into a whole panel or substituting a neighboring test.
    private static let associations: [String: [String]] = [
        "plan": ["followup","recommend","return","repeat","instruction","continue"],
        "recommend": ["plan","advise","advised","suggest","followup","repeat","return"],
        "suggest": ["recommend","plan","advised"], "followup": ["return","repeat","review","surveillance"],
        "finding": ["impression","assessment","imaging"], "impression": ["assessment","finding"],
        "diagnosis": ["assessment","impression"], "medication": ["prescribe","tablet","capsule","mg","mcg"],
        "allergy": ["reaction","hive","rash","anaphylaxis"],
        "dose": ["mg","mcg","tablet","capsule","ml"], "appointment": ["visit","followup"],
        "scan": ["ct","mri","radiograph","ultrasound"], "kidney": ["egfr","creatinine"],
        "thyroid": ["tsh"], "cholesterol": ["ldl","hdl"], "lab": ["cbc","cmp"],
        "abnormal": ["elevated","flagged","high","low"]
    ]

    private static let modalities: Set<String> = ["ct","mri","ultrasound","radiograph","ecg"]
    private static let intents: Set<String> = [
        "allergy","medication","immunization","symptom","followup","plan","recommend","suggest","dose",
        "finding","impression","history","familyhistory","diagnosis","assessment","treatment","therapy","prescribe",
        "lab","scan","appointment","visit","provider","normal","abnormal","risk","screening","surgery","procedure",
        "blood","pain","level","problem","sign","function","side","range","type","specific","reason","size","high","low"
    ]
    private static let stop: Set<String> = Set("""
        a an the my me mine your our his her theirs their i you we he she they it its for from to in of on about at
        above below with within into there here by as than that this these those any all am is are was were be been being
        do does did done have has had having get got getting what which how when where who whom why could would should can
        might may will please help tell give list find show look search read say said saying told explain know information info
        result report document record page file pdf md markdown summary summarize summarise detail question answer note
        include including contain contains mention indicate reveal revealed seem evidence see seen describe described
        anything something everything more check happen happened important key main part relevant concern concerning
        test measurement data value number datum date time compare compared comparison versus vs between difference
        change since over past last latest current recent recently newest first earliest oldest today yesterday week
        month day year ago previous before after period next step new most much many ever still back long ago also
        and or but if so then only just yet no not never without negative positive s t re ve don doesn isn wasn didn
        showing mean specifically related regarding medical health care patient personal actual copy cause reading
        someone anyone whether need needed take taken keep discuss recorded detect detected suggestive possible doing often
        give given gave again using use
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
