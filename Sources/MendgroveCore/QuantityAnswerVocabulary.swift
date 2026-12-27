import Foundation

/// Question words and record titles use the same folding. Match entire phrases,
/// so "LDL" cannot match "VLDL" and "heart rate" cannot match a workout title.
struct QuantityWords {
    let tokens: [String]
    let phrase: String
    private let padded: String

    init(_ raw: String) {
        var text = ""
        text.reserveCapacity(raw.utf8.count)
        let normalized = raw.keyForm
        for scalar in normalized.unicodeScalars {
            switch scalar {
            case "%", "％": text += " percent "
            case "#": text += " absolute "
            case "+": text += " plus "
            case "−": text += " minus "
            case "₂": text += "2"
            case "₁": text += "1"
            case "’", "'": continue
            default:
                if CharacterSet.alphanumerics.contains(scalar) { text.unicodeScalars.append(scalar) }
                else { text.append(" ") }
            }
        }
        if normalized.hasSuffix("-") { text += " minus" }
        tokens = text.split(separator:" ").map(String.init)
        phrase = tokens.joined(separator:" ")
        padded = " " + phrase + " "
    }
    func has(_ words: String) -> Bool { padded.contains(" " + words + " ") }
    func any(_ words: [String]) -> Bool { words.contains(where:has) }
}

enum QuantityNames {
    /// These keys select records for review. They are never arithmetic keys.
    /// In particular, a broad request can find multiple, distinct series.
    private static let vocabulary: [[String]] = [
        ["weight","body weight","body mass","weights","weigh","weighed"],
        ["height","body height"], ["bmi","body mass index"], ["body fat","body fat percentage","body fat percent"],
        ["waist","waist circumference"], ["temperature","body temperature","temp"], ["wrist temperature"],
        ["blood pressure","bp","b p","blood pressures"],
        ["systolic","systolic pressure","systolic blood pressure","systolic bp","sbp","top blood pressure number"],
        ["diastolic","diastolic pressure","diastolic blood pressure","diastolic bp","dbp","bottom blood pressure number"],
        ["heart rate","pulse","pulse rate","hr","heart rates","heart rate daily mean","pulse reading"],
        ["resting heart rate","resting pulse","resting hr","rhr","resting heart rates"],
        ["hrv","heart rate variability","heart rate variability sdnn","heart rate variability sdnn daily mean",
         "heart rate variability daily mean","sdnn"],
        ["overnight hrv","nighttime hrv","overnight heart rate variability"], ["walking heart rate average","walking heart rate"],
        ["resting heart rate sleep mean","sleeping resting heart rate"], ["resting heart rate sleep minimum"],
        ["oxygen saturation","oxygen saturation daily mean","spo2","pulse ox","blood oxygen","blood oxygen saturation"],
        ["respiratory rate","respiration rate","breathing rate","respiratory rate daily mean"],
        ["steps","step count","step counts","daily steps","daily step count","steps daily total","steps taken"],
        ["sleep","sleep duration","time asleep","hours asleep","sleep time","sleep hours","hours of sleep",
         "total sleep","sleep daily total","slept"],
        ["sleep stages","sleep breakdown"], ["deep sleep"], ["light sleep"], ["core sleep"], ["rem sleep"],
        ["awake during sleep","awake time"], ["sleep score","sleep scores"], ["sleep performance"],
        ["stress score","stress","stress score daily mean","stress level"],
        ["stress score sleep mean","sleep stress"], ["heart rate sleep mean","sleeping heart rate","overnight heart rate"],
        ["respiratory rate sleep mean","respiratory rate during sleep"],
        ["oxygen saturation sleep mean","oxygen saturation during sleep"],
        ["oxygen saturation sleep minimum"], ["vo2 max","vo2max"],
        ["active energy","active calories","active energy daily total"], ["total energy","total calories burned"],
        ["exercise","exercise minutes","exercise daily total"], ["stand or roll hours","stand hours","roll hours","stand or roll hours daily total"],
        ["walking distance","walking and running distance","walking and running distance daily total"],
        ["daily distance"], ["flights climbed","flights climbed daily total"],

        ["glucose","blood glucose","blood sugar","blood sugars","sugar levels","serum glucose","plasma glucose",
         "glucose blood","glucose serum","glucose plasma","blood glucose daily mean","glucose mass volume in serum or plasma"],
        ["fasting glucose","glucose fasting","fasting blood sugar","fasting blood glucose","fasting plasma glucose","fbs","fbg","fpg"],
        ["random glucose","glucose random","random blood glucose","random blood sugar","non fasting glucose","nonfasting glucose"],
        ["estimated average glucose","estimated avg glucose","eag"], ["fasting status","was i fasting"],
        ["a1c","a1 c","hba1c","hb a1c","hgb a1c","hemoglobin a1c","haemoglobin a1c","glycated hemoglobin",
         "glycosylated hemoglobin","glycohemoglobin","hemoglobin a1c hemoglobin total in blood"],
        ["cholesterol","cholesterol levels"], ["lipids","lipid panel","lipid profile","cholesterol panel","lipid levels"],
        ["total cholesterol","cholesterol total","cholesterol tot","total chol"],
        ["ldl","ldl c","ldlc","ldl chol","ldl cholesterol","cholesterol ldl","low density lipoprotein",
         "low density lipoprotein cholesterol","bad cholesterol","cholesterol in ldl mass volume in serum or plasma"],
        ["hdl","hdl c","hdlc","hdl chol","hdl cholesterol","cholesterol hdl","high density lipoprotein",
         "high density lipoprotein cholesterol","good cholesterol","cholesterol in hdl mass volume in serum or plasma"],
        ["vldl","vldl c","vldl cholesterol","very low density lipoprotein"],
        ["non hdl","non hdl cholesterol","non hdl c","nonhdl","nonhdl cholesterol"],
        ["ldl hdl ratio","ldl to hdl ratio"], ["cholesterol hdl ratio","cholesterol to hdl ratio","total cholesterol hdl ratio","chol hdl ratio"],
        ["triglycerides","triglyceride","trigs","tg"], ["apob","apo b","apolipoprotein b"], ["lipoprotein a","lp a"],

        ["cbc","complete blood count","full blood count","blood cell count"], ["cmp","comprehensive metabolic panel"],
        ["bmp","basic metabolic panel"], ["metabolic panel"], ["urinalysis","urine test"],
        ["hemoglobin","haemoglobin","hgb","hb"], ["hematocrit","haematocrit","hct"],
        ["wbc","white blood cells","white blood cell count","white count","leukocytes","wbc count"],
        ["rbc","red blood cells","red blood cell count","erythrocytes","rbc count"],
        ["platelets","platelet count","platelet","plt"], ["mcv","mean corpuscular volume"],
        ["mch","mean corpuscular hemoglobin"], ["mchc","mean corpuscular hemoglobin concentration"],
        ["rdw","red cell distribution width","red blood cell distribution width"], ["mpv","mean platelet volume"],
        ["neutrophils","neutrophil count","neutrophil","neuts"], ["lymphocytes","lymphocyte count","lymphocyte","lymphs"],
        ["monocytes","monocyte count","monocyte"], ["eosinophils","eosinophil count","eosinophil"],
        ["basophils","basophil count","basophil"], ["anc","absolute neutrophil count"],
        ["sodium"], ["potassium"], ["calcium"], ["chloride"], ["magnesium"], ["phosphorus","phosphate"],
        ["albumin"], ["globulin"], ["total protein","protein total"], ["creatinine","creatinine serum","serum creatinine"],
        ["bun","blood urea nitrogen","urea nitrogen"], ["bun creatinine ratio","bun to creatinine ratio"],
        ["egfr","estimated gfr","estimated glomerular filtration rate","egfr ckd epi","egfr ckd epi 2021"],
        ["gfr","glomerular filtration rate"], ["carbon dioxide","co2","total co2"], ["anion gap"],
        ["alt","alanine aminotransferase","alt sgpt","sgpt"], ["ast","aspartate aminotransferase","ast sgot","sgot"],
        ["alkaline phosphatase","alk phos","alp"], ["bilirubin","total bilirubin","bilirubin total"],
        ["direct bilirubin","bilirubin direct"], ["indirect bilirubin","bilirubin indirect"],
        ["tsh","thyroid stimulating hormone","thyrotropin"], ["free t4","t4 free","free thyroxine"], ["free t3","t3 free"],
        ["ferritin"], ["iron","iron serum","serum iron"], ["iron saturation","transferrin saturation"], ["tibc","total iron binding capacity"],
        ["vitamin d","vitamin d 25 hydroxy","vitamin d 25 oh","25 oh vitamin d","25 hydroxy vitamin d","vitamin d 25 oh total"],
        ["vitamin b12","b12","vitamin b 12"], ["folate"], ["crp","c reactive protein"],
        ["hs crp","hscrp","high sensitivity crp","high sensitivity c reactive protein"], ["esr","sedimentation rate","sed rate"],
        ["psa","prostate specific antigen","total psa","psa total"], ["free psa","psa free"],
        ["urine glucose","glucose urine","urinary glucose"], ["urine protein","protein urine","urinary protein"],
        ["urine creatinine","creatinine urine","urinary creatinine"], ["urine albumin","albumin urine","urinary albumin"],
        ["urine ph","ph urine"], ["urine culture","culture urine"], ["urine color","color urine"],
        ["hepatitis c antibody","hep c antibody","hcv antibody","hcv ab"], ["covid 19","covid","sars cov 2"]
    ]

    private typealias Phrase = (words: [String], key: String)
    private static let names: [String:String] = {
        var result = [String:String]()
        for spellings in vocabulary { for name in spellings { result[name] = spellings[0] } }
        return result
    }()
    private static let starts: [String:[Phrase]] = {
        var first = [String:[Phrase]]()
        for (name,key) in names {
            let words = name.split(separator:" ").map(String.init)
            if let initial = words.first { first[initial, default:[]].append((words,key)) }
        }
        return first.mapValues { $0.sorted { $0.words.count > $1.words.count } }
    }()

    static let stages: Set<String> = ["deep sleep","core sleep","light sleep","rem sleep","awake during sleep"]
    static let cholesterol: Set<String> = ["ldl","hdl","vldl","non hdl","total cholesterol","cholesterol"]
    static let glucose: Set<String> = ["glucose","fasting glucose","random glucose"]
    static let differential: Set<String> = ["neutrophils","lymphocytes","monocytes","eosinophils","basophils","anc"]
    static let pressure: Set<String> = ["systolic","diastolic","blood pressure"]
    static let panels: Set<String> = ["cbc","cmp","bmp","metabolic panel","urinalysis"]
    static let additive = Set(["steps","sleep","exercise","active energy","total energy","stand or roll hours",
                               "daily distance","walking distance","flights climbed"]).union(stages)

    static func supportsTotal(_ measure:String,unit:String) -> Bool {
        switch measure {
        case "steps": return ["step","steps","count"].contains(unit)
        case "flights climbed": return ["count","flights"].contains(unit)
        case "stand or roll hours": return ["count","hours","h","hr"].contains(unit)
        case "sleep","exercise","deep sleep","light sleep","core sleep","rem sleep","awake during sleep":
            return ["h","hr","hrs","hour","hours","min","mins","minute","minutes","s","sec","seconds"].contains(unit)
        case "active energy","total energy": return ["kcal","cal","Cal","kJ","J"].contains(unit)
        case "daily distance","walking distance": return ["km","m","mi","ft","miles"].contains(unit)
        default: return false
        }
    }

    /// Consume the longest phrase first. "Low density lipoprotein" contains
    /// neither a request for a minimum nor a separate cholesterol-panel query.
    static func requests(_ tokens: [String]) -> (keys:Set<String>, remaining:[String]) {
        var keys = Set<String>(), rest = [String](), i = 0
        while i < tokens.count {
            let slice = tokens[i...]
            if let match = starts[tokens[i]]?.first(where: { slice.starts(with:$0.words) }) {
                keys.insert(match.key)
                i += match.words.count
            } else {
                rest.append(tokens[i])
                i += 1
            }
        }
        return (keys,rest)
    }

    static func expanded(_ keys:Set<String>) -> Set<String> {
        var result = keys
        if keys.contains("blood pressure") { result.formUnion(pressure) }
        if keys.contains("cholesterol") || keys.contains("lipids") { result.formUnion(cholesterol) }
        if keys.contains("lipids") { result.insert("triglycerides") }
        if keys.contains("glucose") { result.formUnion(glucose) }
        if keys.contains("sleep stages") { result.formUnion(stages) }
        if keys.contains("anc") { result.insert("neutrophils") }
        if keys.contains("neutrophils") { result.insert("anc") }
        if keys.contains("metabolic panel") { result.formUnion(["cmp","bmp"]) }
        return result
    }

    /// Do not search inside an arbitrary title for a substring. Only remove
    /// known printed modifiers, retaining specimen names and ratios.
    static func recordKey(_ name: QuantityWords) -> String? {
        if let key = names[name.phrase] { return key }
        let trimmed = name.tokens.filter { !["calc","calculated","calculation","calcu","direct","nih","by",
                                             "abs","absolute","percent","pct","level","test","result"].contains($0) }
        return names[trimmed.joined(separator:" ")]
    }
}
