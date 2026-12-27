import Foundation

/// A deliberately small set of operations on the supplied rows. The caller
/// owns calendar scoping, document search and handling other question types.
struct QuantityQuestion {
    enum Statistic: Equatable { case average, highest, lowest, total, count }
    enum Flag {
        case above, below, outside, inside
        func accepts(_ status: RangeStatus) -> Bool {
            switch self {
            case .above: status == .above
            case .below: status == .below
            case .outside: status.flagged
            case .inside: status == .inside
            }
        }
    }
    enum Operation: Equatable {
        case latest, earliest, previous, list, labs, trend, compare, statistics([Statistic])
    }
    let keys: Set<String>
    let custom: String?
    let operation: Operation
    let labOnly, textOnly, wantsRange, recentDay, needsDaily, calculated, direct, percent, absolute: Bool
    let brands: Set<String>
    let namedSource: String?
    let flag: Flag?
    let countFlags: Bool
    let lastCount: Int?
    let expectedDays: Int?
    let unit: String?
    let resultWord: String?
    var broad: Bool { keys.isEmpty && custom == nil }

    // Only used for searching for a whole, nonstandard test title. Do not
    // apply this simplification to saved titles, units, sources or excerpts.
    private static let framing = Set("""
    what whats are is was were my i ive did do have had has hasnt show give tell list display chart graph plot find check
    can could you me us the an a please on for of in all any levels level value values number numbers results result test tests
    lab labs report reports measured recorded measurement measurements reading readings most first latest earliest last recent
    previous prior current newly new range ranges reference reported limit limits dates date average mean highest
    lowest maximum minimum trend trends changed change changing history over time compare comparison to and vs or
    how when much many long far your from at with during this past week weeks month months day days year years
    last today yesterday before after back between recently since out outside abnormal flagged normal numerical text qualitative
    """.split(whereSeparator:\.isWhitespace).map(String.init))

    // Resist partial matches such as LDL-P being answered from LDL or
    // "calcium score" from an ordinary serum calcium measurement.
    private static let modifiers = Set("""
    that these those been get just return here s ve now got take took who which where there about does as only currently
    data charted tracked view saved measure records record look up lookup checked ever see times very newest
    per each every daily night nights overall duration total sum altogether combined hours minutes hour amount across
    changes difference trending go went gone increase decrease increased decreased gained lost rise fall vary varied higher lower versus compared
    against immediately initial starting oldest earlier whole down flags abnormalities outliers beyond inside within than
    above below high low elevated interval references labwork bloodwork work blood panel panels
    calculated calc direct percent percentage pct absolute abs listed written shown min max peak averaged avg largest
    smallest heaviest lightest fewest shortest longest count counted exact known available non numeric quantitative
    source collected collection according using by via tracker watch device home cuff scale phone apple health
    garmin connect fitbit oura whoop polar quest labcorp kg lb lbs pounds kilograms kilos mmol mg dl l full top bottom
    """.split(whereSeparator:\.isWhitespace).map(String.init))

    init?(_ question: String) {
        guard !question.isEmpty, question.utf8.count <= 4096 else { return nil }
        let q = QuantityWords(question)
        guard !q.tokens.isEmpty, q.tokens.count <= 160 else { return nil }
        // A quote or calculation does not explain a cause, assess risk,
        // recommend treatment, or answer a question about another record.
        guard !q.any(["why","because","cause","causes","caused","explain","interpret","interpretation",
                      "should","would","could i","what if","what does","what is a","what is an","definition",
                      "how do i","how can","how to","how should","how much should","improve my","lower my",
                      "reduce my","raise my","normal for","healthy","safe","dangerous","worry","worried","concerning",
                      "need to","bad for","ok","okay","diagnosis","diagnose","risk","risks","predict","forecast","enough",
                      "do i have high","do i have low","do i have a","do i have diabetes","am i","based on","related to",
                      "suggest","recommend","means","indicate","affect","impact","correlation","correlate","associated",
                      "treatment","medication","medications","medicine","medicines","meds","dose","dosage","taking",
                      "allergy","allergies","doctor","visit","appointments","appointment","notes","pdf","documents",
                      "document","pages","page","scans","workout","workouts","runs","running","cycling","training",
                      "tomorrow","next week","next month","convert","target","goal","goals","percentile","median",
                      "standard deviation","variance","mode","rolling","moving average","per week","per month",
                      "by week","by day","by month","by year","by quarter","each week","each month","each year",
                      "how often","how frequently","how many times","family","not","never","except","without"]),
              !question.contains(where: { "<>≤≥".contains($0) }) else { return nil }
        if q.phrase.hasPrefix("what is ") && !q.any(["my","recorded","latest","last","average","highest","lowest"]) { return nil }
        let (requested,left) = QuantityNames.requests(q.tokens)
        let remainder = QuantityWords(left.joined(separator:" "))
        let source = Self.source(in:q.tokens)
        if !requested.isEmpty {
            guard left.allSatisfy({ token in
                Self.framing.contains(token) || Self.modifiers.contains(token) || source.words.contains(token) ||
                    Self.timeWords.contains(token) || Self.numbers[token] != nil || token.allSatisfy(\.isNumber)
            }) else { return nil }
        }
        let hasLimits = remainder.any(["range","ranges","reference","limits","limit","normal interval"])
        let lab = q.any(["labs","lab","labwork","bloodwork","blood work","blood tests","blood test","panels","blood panel"]) ||
            (requested.isEmpty && q.any(["test results","latest tests","recent tests","latest results","recent results"]))
        let latest = remainder.any(["latest","most recent","newest","last lab","last labs","last test","last tests","last report","last panel"])
        let result = remainder.any(["results","result","tests","test","numbers","measurements","readings"])
        let above = remainder.any(["high","higher than range","higher than normal","above","elevated"])
        let below = remainder.any(["low","lower than range","lower than normal","below"])
        let outside = remainder.any(["outside","out of range","out of the range","out of normal","out of reference",
                                     "flags","flagged","abnormal","abnormalities","off range","outliers","beyond"]) ||
            (hasLimits && remainder.has("out of"))
        let inside = remainder.any(["in range","within range","within the range","in the normal range","within normal limits"])
        let rangeQuestion = outside || above || below || inside
        // Unsupported thresholds and cross-period operations must not turn
        // into ordinary latest-value matches.
        if q.tokens.indices.contains(where: { i in
            guard i > 0, q.tokens[i].first?.isNumber == true else { return false }
            let before = q.tokens[i-1]
            if ["above","below","than","under","exceeding","exceeded","reached","at"].contains(before) { return true }
            return before == "over" && !(i+1 < q.tokens.count && Self.timeUnits.contains(q.tokens[i+1]))
        }) { return nil }
        if remainder.any(["ratio","index","antibody","antibodies","tolerance","sensitivity","risk score","mass","fraction","particle",
                          "serum glucose","fasting","nonfasting","urine","urinary","plasma","calorie deficit",
                          "free","total protein","mass volume","after meals","before meals","standing","seated","sitting",
                          "sleeping","overnight","awake","at night","morning","afternoon","evening","hourly",
                          "percent change","percentage change","by source","before and after","instead of","versus last year",
                          "vs last year","vs last month","vs last week","compared to last year","compared to last month",
                          "compared to last week","week over week","year over year"]) && !requested.isEmpty { return nil }
        if remainder.any(["positive","negative"]) && !requested.isEmpty { return nil }
        let isPanel = !requested.isDisjoint(with:QuantityNames.panels)
        let selections = QuantityNames.expanded(requested)
        let generic = requested.isEmpty && (lab || (rangeQuestion && (result || hasLimits || outside)))
        var other: String?
        if requested.isEmpty && !generic {
            let words = q.tokens.filter { !Self.framing.contains($0) }
            guard !words.isEmpty else { return nil }
            other = words.joined(separator:" ")
        } else if generic {
            // Preserve a named, nonstandard test even for questions about
            // flags. An unrelated panel must never stand in for that test.
            let rest = left.filter { !Self.framing.contains($0) && !Self.modifiers.contains($0) &&
                !Self.labFraming.contains($0) && !source.words.contains($0) &&
                !$0.allSatisfy(\.isNumber) && Self.numbers[$0] == nil && !Self.timeWords.contains($0) }
            if !rest.isEmpty { other = rest.joined(separator:" ") }
        }
        var selectedCount: Int?, days: Int?
        for (i,token) in q.tokens.enumerated() where i > 0 && ["past","last","latest","recent","previous"].contains(q.tokens[i-1]) {
            if token == "week" { days = 7; continue }
            guard let count = Int(token) ?? Self.numbers[token], (1...10_000).contains(count) else { continue }
            if q.tokens.indices.contains(i+1), Self.timeUnits.contains(q.tokens[i+1]) {
                let unit = q.tokens[i+1]
                if unit == "day" || unit == "days" { days = count }
                if unit == "week" || unit == "weeks" { days = count * 7 }
            } else { selectedCount = count }
        }
        if q.any(["today","yesterday","last night"]) { days = 1 }
        let history = remainder.any(["history","all","list","each","individual","readings","measurements","values","per day","per night"])
        let comparing = remainder.any(["compare","comparison","compared","vs","versus","previous two","difference"])
        let trend = remainder.any(["changed","changes","change","changing","trend","trends","trending","over time",
                                   "go up","go down","went up","went down","gone up","gone down","increased","decreased",
                                   "increase","decrease","gained","lost","vary","varied","first and last","first and latest"]) ||
            (!rangeQuestion && remainder.any(["higher","lower","rise","fall"]))
        var stats = [Statistic]()
        let perDay = remainder.any(["a day","per day","a night","per night","each day","each night"])
        if remainder.any(["average","averaged","mean","avg"]) ||
            (perDay && q.any(["how many","how much","how long"])) { stats.append(.average) }
        if remainder.any(["highest","maximum","max","peak","largest","most steps","longest","heaviest"]) ||
           q.has("most steps") { stats.append(.highest) }
        if remainder.any(["lowest","minimum","min","smallest","shortest","lightest"]) ||
           q.has("fewest steps") { stats.append(.lowest) }
        let quantity = !requested.isEmpty && requested.isSubset(of:QuantityNames.additive)
        let explicitTotal = remainder.any(["total","sum","altogether","combined","in all","add up"]) ||
            (stats.isEmpty && q.has("total sleep") && q.any(["past","week","days","month","this year"]))
        if explicitTotal && !quantity { return nil }
        if explicitTotal || (quantity && stats.isEmpty && !latest && !comparing && !trend &&
                              q.any(["how many steps","how many flights","how many hours","how long did i sleep","how much did i sleep"])) {
            stats.append(.total)
        }
        let flagCount = rangeQuestion && q.has("how many") && (result || lab || isPanel)
        if !flagCount && remainder.any(["count","how many readings","how many results","how many tests","how many measurements"]) &&
            !explicitTotal { stats.append(.count) }
        if !stats.isEmpty && (comparing || trend || rangeQuestion || generic || isPanel ||
                              remainder.any(["highest average","lowest average","maximum mean","minimum mean","mean of averages"])) { return nil }
        if (comparing || trend) && (generic || isPanel || requested.count > 1 && !requested.isSubset(of:QuantityNames.pressure)) { return nil }
        if (generic || isPanel) && (remainder.any(["difference","changed","between reports","previous panel"]) ||
                                     selectedCount != nil && q.any(["reports","panels"])) { return nil }
        if remainder.has("normal") && !hasLimits && !rangeQuestion && !result && requested.isEmpty { return nil }
        let flagList = rangeQuestion && (generic || isPanel || flagCount || remainder.any(["which","when","ever","all","any","show","list","flags","flagged","results","readings"]))
        countFlags = flagCount
        if flagList {
            flag = inside && !outside ? .inside : above && !below && !outside ? .above :
                below && !above && !outside ? .below : .outside
        } else { flag = nil }
        if !stats.isEmpty { operation = .statistics(stats) }
        else if comparing || trend {
            let prior = remainder.any(["previous","prior","last time","last reading","previous reading","last two","last 2","compared to my last"])
            operation = prior || (comparing && !remainder.any(["first","earliest","over time"])) ? .compare : .trend
        }
        else if flagList || (generic && other == nil) || isPanel { operation = .labs }
        else if remainder.any(["first","earliest","oldest","initial","starting"]) { operation = .earliest }
        else if remainder.any(["previous","prior","before last"]) &&
                    selectedCount == nil && !remainder.any(["previous week","previous year","previous month"]) { operation = .previous }
        else if selectedCount != nil || history && !latest { operation = .list }
        else { operation = .latest }
        keys = selections
        custom = other
        // A named panel combined with a specific test restricts that test.
        labOnly = isPanel || (lab && (requested.isEmpty || source.phrase == nil))
        textOnly = remainder.any(["qualitative","text","non numeric"])
        resultWord = remainder.has("negative") ? "negative" : remainder.has("positive") ? "positive" : nil
        wantsRange = hasLimits || rangeQuestion || remainder.has("normal")
        recentDay = latest || ((generic || isPanel) && !rangeQuestion && !history && days == nil &&
                               !remainder.any(["all","past","since","months","years"]))
        needsDaily = perDay || remainder.has("daily") || q.any(["daily steps","daily step count"])
        calculated = remainder.any(["calculated","calc"])
        direct = remainder.has("direct")
        percent = remainder.any(["percent","percentage","pct"])
        absolute = remainder.any(["absolute","abs"]) || requested.contains("anc")
        var selectedBrands = Set(["apple watch","garmin","fitbit","oura","whoop","polar","quest","labcorp"].filter(q.has))
        if q.has("apple health") && !q.has("apple watch") { selectedBrands.insert("apple health") }
        brands = selectedBrands
        namedSource = source.phrase
        lastCount = selectedCount
        expectedDays = days
        if q.any(["in kg","in kilograms","in kilos"]) { unit = "kg" }
        else if q.any(["in lb","in lbs","in pounds"]) { unit = "lb" }
        else if q.has("in mg dl") { unit = "mg/dL" }
        else if q.has("in mmol l") { unit = "mmol/L" }
        else { unit = nil }
    }

    /// A named lab or home device is a restriction, never a scoring boost.
    /// Keep dates and generic phrases such as "from my last lab report" out.
    private static func source(in tokens:[String]) -> (phrase:String?, words:Set<String>) {
        for (i,word) in tokens.enumerated() where word == "from" || word == "at" || word == "by" {
            let tail = tokens.dropFirst(i+1).drop { ["my","the","a","an"].contains($0) }
            guard let first = tail.first, !framing.contains(first), !timeWords.contains(first),
                  !first.hasPrefix("20"), !first.hasPrefix("19") else { continue }
            var name = [String]()
            for value in tail.prefix(8) {
                if ["in","during","since","from","on","to","over","for","last","this","at","when","and","or",
                    "reported","recorded","results","readings","records","reports","report"].contains(value) { break }
                name.append(value)
                if ["lab","labs","clinic","hospital","center","centre","diagnostics","cuff","scale"].contains(value) { break }
            }
            guard !name.isEmpty && !name.contains(where: { ["garmin","apple","fitbit","oura","whoop","polar","quest","labcorp"].contains($0) }) else { continue }
            if name.contains(where: { ["lab","labs","clinic","hospital","center","centre","diagnostics","cuff","scale"].contains($0) }) {
                return (name.joined(separator:" "), Set(name))
            }
        }
        return (nil,[])
    }

    private static let numbers = ["one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,
                                  "eleven":11,"twelve":12,"fourteen":14,"thirty":30,"sixty":60,"ninety":90]
    private static let timeUnits = Set("day days week weeks month months year years night nights".split(separator:" ").map(String.init))
    private static let timeWords = Set("january february march april may june july august september october november december".split(separator:" ").map(String.init))
    private static let labFraming = Set("""
    came done performed received positive negative anything ones their theirs its given provided specified marked
    fell off found identified considered individual
    """.split(whereSeparator:\.isWhitespace).map(String.init))
}
