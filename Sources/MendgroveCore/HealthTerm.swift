import Foundation

/// Brief, offline descriptions of common measurements. Matching is by a
/// complete label and specimen, never by substring or the person's result.
/// The URLs are fixed reading links. Opening one is always a user action.
public struct HealthTerm:Sendable,Hashable,Identifiable {
    public let title:String
    public let explanation:String
    public let reference:URL
    public var id:String { title }
    private let aliases:[String]

    private init(_ title:String,_ explanation:String,_ page:String,_ aliases:[String] = []) {
        self.title = title
        self.explanation = explanation
        let path = page.contains(".htm") ? page : "lab-tests/\(page)/"
        self.reference = URL(string:"https://medlineplus.gov/"+path)!
        self.aliases = aliases
    }

    private static func key(_ title:String) -> String {
        title.keyForm.split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }
    private static let index:[String:Self] = {
        var list = [String:Self]()
        for term in all {
            for alias in [term.title]+term.aliases {
                list[key(alias)] = term
            }
        }
        return list
    }()
    public static func named(_ name:String) -> Self? { index[key(name)] }
    public static func matching(_ query:String) -> [Self] {
        let text = key(query)
        let selected = named(query)
        let included = all.filter { term in
            text.isEmpty || ([term.title] + term.aliases).contains { key($0).contains(text) }
        }
        return included.sorted { a,b in
            if a != b && (a == selected || b == selected) { return a == selected }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    public static func forReading(_ record:Record) -> Self? {
        guard record.kind == .measurement || record.kind == .labText else { return nil }
        let panel = key(record.lab?.panel ?? "")
        let tokens = Set(panel.split(whereSeparator:{ !$0.isLetter }).map(String.init))
        let urine = !tokens.isDisjoint(with:["urine","urinalysis","urinary","ua","uacr"])
        if ["fluid","csf","stool","saliva","blood gas","semen","sputum"].contains(where:panel.contains) { return nil }
        for name in [record.title,record.lab?.printedName].compactMap({ $0 }) {
            var text = key(name)
            for suffix in [", urine",", ua"," (urine)"," (ua)"," urine"," ua"] where text.hasSuffix(suffix) {
                text = "urine " + String(text.dropLast(suffix.count))
                break
            }
            if text.hasPrefix("ua ") { text = "urine " + text.dropFirst(3) }
            if urine && !text.hasPrefix("urine ") && !text.hasPrefix("urinalysis") {
                if let term = index["urine "+text] { return term }
                continue
            }
            if let term = index[text] { return term }
        }
        return nil
    }

    /// Definition requests are distinct from personal lookups such as
    /// "What was my LDL?" or "What does my result mean for me?"
    static func definition(_ question:String) -> Self? {
        var query = key(question).trimmingCharacters(in:CharacterSet(charactersIn:"?.! "))
        if query.hasPrefix("please ") { query = String(query.dropFirst(7)) }
        let prefixes = ["what is ","what’s ","what's ","what are ","what does ","what do ","define ","explain ","what exactly is ","tell me about "]
        guard let prefix = prefixes.first(where:query.hasPrefix) else { return nil }
        query.removeFirst(prefix.count)
        for start in ["an ","a ","the "] where query.hasPrefix(start) { query.removeFirst(start.count); break }
        for end in [" in plain english"," in simple terms"," mean"," measure"," stand for"," test"," level"," levels"] where query.hasSuffix(end) {
            if let exact = named(query) { return exact }
            query.removeLast(end.count)
        }
        return query.count >= 2 ? named(query) : nil
    }

    private static let blood = "complete-blood-count-cbc"
    private static let differential = "blood-differential"
    private static let indices = "red-blood-cell-rbc-indices"
    private static let chemistry = "comprehensive-metabolic-panel-cmp"
    private static let fats = "cholesterol-levels"
    private static let liver = "liver-function-tests"
    private static let protein = "total-protein-and-albumin-globulin-a-g-ratio"
    private static let pressure = "measuring-blood-pressure"
    private static let urineExam = "ency/article/003579.htm"
    private static let ironPanel = "iron-tests"
    private static let filtration = "estimated-glomerular-filtration-rate-egfr-and-gfr-tests"

    public static let all:[Self] = common + chemistryAndBlood + hormones + urinalysis
    private static let common:[Self] = [
        Self("Reference range","The lab’s comparison limits for a test. They can vary by lab and method. A result inside or outside those limits is only one part of your health picture.", "how-to-understand-your-lab-results",["reference interval","normal range","reported range"]),
        Self("Complete blood count","A group of tests that counts blood cells and checks features such as the size of red cells.",blood,["cbc","complete blood count (cbc)"]),
        Self("White blood cells","Cells that help defend your body against infection. This count includes several kinds of immune cells.",blood,["wbc","wbc count","white blood cell count","white blood cells (wbc)","leukocytes"]),
        Self("Red blood cells","Cells that carry oxygen around your body. This test counts them in a sample of blood.",blood,["rbc","rbc count","red blood cell count","red blood cells (rbc)","erythrocytes"]),
        Self("Hemoglobin","The protein in red blood cells that carries oxygen. This test measures how much is in the blood.",blood,["hgb","hb","hemoglobin (hgb)"]),
        Self("Hematocrit","The share of your blood volume made up of red blood cells.",blood,["hct","hematocrit (hct)"]),
        Self("Platelets","Small parts of blood that help form clots to stop bleeding. This test counts them.",blood,["plt","platelet count","platelets (plt)"]),
        Self("Mean cell volume","MCV describes the average size of a red blood cell.",indices,["mcv","mean corpuscular volume"]),
        Self("Mean cell hemoglobin","MCH describes how much oxygen-carrying protein an average red blood cell contains.",indices,["mch","mean corpuscular hemoglobin"]),
        Self("Mean cell hemoglobin concentration","MCHC describes how concentrated the oxygen-carrying protein is inside red blood cells.",indices,["mchc","mean corpuscular hemoglobin concentration"]),
        Self("Red cell distribution width","RDW describes how much the sizes of your red blood cells vary.",indices,["rdw","rdw-cv","rdw-sd"]),
        Self("Neutrophils","White blood cells that help fight germs. A percentage shows their share of white cells. An absolute value is a count.",differential,["neutrophils %","neutrophils (absolute)","neutrophils absolute","absolute neutrophils","absolute neutrophil count","anc","neutrophils, absolute"]),
        Self("Lymphocytes","White blood cells involved in immune responses, including the cells that make antibodies.",differential,["lymphs","lymphs (absolute)","lymphocytes (absolute)","lymphocytes %","absolute lymphocytes","lymphocytes absolute","lymphocytes, absolute"]),
        Self("Monocytes","White blood cells that help remove germs and clear away dead cells.",differential,["monocytes %","monocytes (absolute)","absolute monocytes","monocytes absolute","monocytes, absolute"]),
        Self("Eosinophils","White blood cells involved in allergies and in fighting certain parasites.",differential,["eosinophils %","eos","eos (absolute)","absolute eosinophils","eosinophils absolute","eosinophils, absolute"]),
        Self("Basophils","White blood cells that release substances during allergic reactions.",differential,["basophils %","basos","baso (absolute)","absolute basophils","basophils absolute","basophils, absolute"]),
        Self("Metabolic panel","A set of blood tests covering blood sugar, minerals and kidney function. A comprehensive panel adds tests such as proteins and liver enzymes.",chemistry,["cmp","comprehensive metabolic panel","basic metabolic panel","bmp"]),
        Self("Blood glucose","The amount of sugar in the blood when the sample was taken. Glucose supplies energy to cells.","blood-glucose-test",["glucose","blood sugar","fasting glucose","glucose, fasting","glucose, serum","glucose, random","fasting blood glucose"]),
        Self("Hemoglobin A1c","The percentage of hemoglobin with sugar attached. It reflects average blood sugar over roughly two to three months.","hemoglobin-a1c-hba1c-test",["hba1c","a1c","hgb a1c","hemoglobin a1c (hba1c)","hemoglobin a1c (a1c)"]),
        Self("Creatinine","A waste product from muscle activity. The kidneys remove it from the blood. It is often used to estimate kidney filtration.","creatinine-test",["creatinine, serum","serum creatinine","creatinine, blood"]),
        Self("Estimated kidney filtration rate","eGFR estimates how quickly the kidneys filter blood, often using a creatinine result.","estimated-glomerular-filtration-rate-egfr-and-gfr-tests",["egfr","e-gfr","estimated glomerular filtration rate","egfr (ckd-epi)","egfr creatinine","egfr ckd-epi 2021"]),
        Self("Blood urea nitrogen","BUN measures nitrogen from urea, a waste product made when the body breaks down protein. The kidneys remove urea.","bun-blood-urea-nitrogen",["bun","urea nitrogen","urea nitrogen, blood","bun (blood urea nitrogen)"]),
        Self("Calcium","A mineral used by bones, muscles and nerves. This test checks calcium in the blood.","calcium-blood-test",["calcium, serum","calcium, total"]),
        Self("Sodium","An electrically charged mineral that helps balance fluid in the body.",chemistry,["sodium, serum","sodium (na)","na"]),
        Self("Potassium","An electrically charged mineral that helps nerves and muscles work.",chemistry,["potassium, serum","potassium (k)","k"]),
        Self("Chloride","A mineral that helps maintain fluid and acid balance in the body.",chemistry,["chloride, serum","chloride (cl)","cl"]),
        Self("Bicarbonate","A substance in blood that helps balance acids. Most of the carbon dioxide measured on a chemistry panel is in this form.","carbon-dioxide-co2-in-blood",["co2","co₂","carbon dioxide","carbon dioxide, total","total co2","co2, total","hco3"]),
        Self("Anion gap","A number calculated from several blood minerals. It helps clinicians check the balance of acids in the blood.","anion-gap-blood-test"),
        Self("Albumin","The most abundant protein in the blood. Your liver makes it.",chemistry,["albumin, serum"]),
        Self("Total protein","The combined amount of albumin and globulins, two main groups of proteins in the blood.",protein,["protein, total","protein total"]),
        Self("Globulin","A group of proteins that move substances through the body and help fight infections.",protein,["globulin, total","globulins"]),
        Self("Albumin to globulin ratio","A comparison of two groups of blood proteins. You may see it written as the A/G ratio.",protein,["a/g ratio","albumin/globulin ratio","albumin/globulin","alb/glob ratio"]),
        Self("Bilirubin","A substance made when old red blood cells break down. Your liver helps remove it.",chemistry,["bilirubin, total","bilirubin total","total bilirubin"]),
        Self("Alanine aminotransferase","ALT is an enzyme found mainly in the liver. This test measures its activity in the blood.",liver,["alt","alt (sgpt)","sgpt","alanine transaminase"]),
        Self("Aspartate aminotransferase","AST is an enzyme in liver and other cells. This test measures its activity in the blood.",liver,["ast","ast (sgot)","sgot"]),
        Self("Alkaline phosphatase","ALP is an enzyme found in tissues including the liver and bones. This test measures its activity in the blood.",liver,["alp","alk phos","alkaline phosphatase (alp)"]),
        Self("Lipid panel","Blood tests that measure cholesterol carried by different particles, along with fats called triglycerides.",fats,["lipids","lipid profile","cholesterol panel"]),
        Self("Total cholesterol","The total amount of cholesterol in the blood, including cholesterol carried by LDL and HDL.",fats,["cholesterol","cholesterol, total","cholesterol total"]),
        Self("LDL cholesterol","LDL stands for low-density lipoprotein. It carries cholesterol in the blood. This result measures the cholesterol carried by LDL.",fats,["ldl","ldl-c","ldl calculated","ldl cholesterol calculated","ldl cholesterol calc","ldl chol calc (nih)","ldl cholesterol (calculated)","ldl cholesterol, calculated","ldl cholesterol, direct","ldl direct","direct ldl"]),
        Self("HDL cholesterol","HDL stands for high-density lipoprotein. It carries cholesterol back to the liver. This test measures the cholesterol carried by HDL.","hdlthegoodcholesterol.html",["hdl","hdl-c","cholesterol, hdl"]),
        Self("VLDL cholesterol","Cholesterol carried by very-low-density lipoprotein. Labs often estimate it using the triglyceride result.",fats,["vldl","vldl cholesterol cal","vldl cholesterol calculated"]),
        Self("Triglycerides","Fats that store energy for later use. This test measures how much is circulating in the blood.","triglycerides-test",["triglyceride","trig"]),
        Self("Thyroid-stimulating hormone","TSH signals the thyroid gland to make thyroid hormones. This test measures the signal in your blood.","tsh-thyroid-stimulating-hormone-test",["tsh","thyroid stimulating hormone"]),
        Self("Vitamin D","A vitamin that helps your body absorb calcium. A common test measures the form called 25-hydroxyvitamin D.","vitamin-d-test",["vitamin d, 25-hydroxy","vitamin d 25-hydroxy","25-hydroxy vitamin d"]),
        Self("Prostate-specific antigen","PSA is a protein made by cells in the prostate. This test measures it in the blood.","prostate-specific-antigen-psa-test",["psa","prostate specific antigen","psa, total","total psa"]),
        Self("Systolic blood pressure","The first number in a blood pressure reading. It measures pressure in the arteries as the heart beats.",pressure,["systolic","systolic bp"]),
        Self("Diastolic blood pressure","The second number in a blood pressure reading. It measures pressure in the arteries between heartbeats.",pressure,["diastolic","diastolic bp"]),
        Self("Heart rate","How many times your heart beats in one minute. A resting rate is measured while you’re at rest.","ency/article/003399.htm",["pulse","resting heart rate","heart rate · daily mean","pulse rate"]),
        Self("Oxygen saturation","An estimate of how much of the blood’s oxygen-carrying capacity is in use. A pulse oximeter uses light to estimate this.","pulse-oximetry",["spo2","spo₂","blood oxygen","oxygen saturation (spo2)"]),
        Self("Urine glucose","A check for sugar in a urine sample. Blood glucose is measured separately.","glucose-in-urine-test",["glucose in urine"]),
        Self("Urine protein","A check for protein in a urine sample.","protein-in-urine",["protein in urine"]),
        Self("Urine ketones","A check for substances made when the body uses fat for energy.","ketones-in-urine",["ketones in urine"]),
        Self("Urine nitrites","A check for compounds that certain bacteria can produce in urine.","nitrites-in-urine",["urine nitrite","nitrites in urine"]),
        Self("Urine blood","A check for blood in a urine sample.","blood-in-urine",["blood in urine","urine occult blood"]),
        Self("Urine specific gravity","A measure of how concentrated or dilute the urine sample is.","ency/article/003587.htm",["specific gravity, urine"]),
        Self("Urine pH","A measure of how acidic or alkaline the urine sample is.","ency/article/003583.htm",["ph, urine"])
    ]
}

private extension HealthTerm {
    static let chemistryAndBlood:[Self] = [
        Self("Blood pressure","The force of blood against artery walls. The first number is measured during a heartbeat and the second between beats.",pressure,["bp"]),
        Self("Fasting status","Whether you went without food and drinks other than plain water before a blood draw. The time required depends on the test.","fasting-for-a-blood-test",["fasting","fasting state"]),
        Self("BUN to creatinine ratio","The lab divides blood urea nitrogen by the creatinine level. Both are waste products that the kidneys remove from blood.",chemistry,["bun/creatinine ratio","bun/creat ratio","bun/creatinine","bun creatinine ratio"]),
        Self("Cystatin C","A protein made by many cells. Its level in blood can help estimate how well the kidneys filter blood.",filtration,["cystatin-c","cystatin c, serum"]),
        Self("Uric acid","A waste product formed when your body breaks down substances called purines. The kidneys remove much of it through urine.","uric-acid-test",["urate","serum uric acid"]),
        Self("Magnesium","A mineral used by nerves and muscles. A blood test usually measures the amount in the liquid part of your blood.","magnesium-blood-test",["magnesium, serum","serum magnesium"]),
        Self("Red blood cell magnesium","The amount of magnesium inside red blood cells. A serum magnesium test measures it in the fluid around the cells.","magnesium-blood-test",["rbc magnesium","magnesium, rbc","magnesium rbc"]),
        Self("Phosphate","A mineral containing phosphorus. Your body uses it to build bones and teeth and to make energy.","phosphate-in-blood-test",["phosphorus","phosphate, serum","phosphorus, serum"]),
        Self("Gamma-glutamyl transferase","GGT is an enzyme found mainly in the liver. It is often checked alongside other liver tests.","gamma-glutamyl-transferase-ggt-test",["ggt","gamma gt","gamma-glutamyl transpeptidase","g-g-t"]),
        Self("Creatine kinase","An enzyme found especially in muscle. This test measures its activity in blood.","creatine-kinase-test",["ck","cpk","creatine phosphokinase","creatine kinase, total"]),
        Self("Homocysteine","An amino acid in the blood. Several B vitamins help the body break it down.","homocysteine-test",["homocyst(e)ine"]),
        Self("Ferritin","A protein that stores iron. The amount in blood helps clinicians estimate the body’s iron stores.","ferritin-blood-test",["ferritin, serum","serum ferritin"]),
        Self("Iron","A mineral used to make hemoglobin, which carries oxygen in red blood cells. Serum iron measures iron circulating in the blood.",ironPanel,["serum iron","iron, serum","iron, total"]),
        Self("Transferrin","A protein that carries iron through the bloodstream.",ironPanel),
        Self("Total iron binding capacity","TIBC estimates how much iron the proteins in a blood sample could carry in total.",ironPanel,["tibc","total iron-binding capacity","iron binding capacity","iron bind.cap.(tibc)"]),
        Self("Unsaturated iron binding capacity","UIBC estimates how much more iron the blood’s carrier proteins could hold.",ironPanel,["uibc","unsaturated iron-binding capacity"]),
        Self("Iron saturation","The percentage of the blood’s iron-carrying capacity that’s in use. It compares serum iron with total iron binding capacity.","ency/article/003488.htm",["transferrin saturation","iron % saturation","tsat","% saturation"]),
        Self("Vitamin B12","Also called cobalamin. It helps maintain nerves and blood cells. This test measures the amount in the sample.","vitamin-b-test",["b12","vitamin b-12","cobalamin"]),
        Self("Folate","A B vitamin that helps the body make new cells. Serum folate measures the amount in the liquid part of blood.","vitamin-b-test",["serum folate","folate, serum","vitamin b9","folic acid"]),
        Self("C-reactive protein","CRP is a protein the liver makes in response to inflammation. The result alone can’t identify where the inflammation is or what caused it.","c-reactive-protein-crp-test",["crp","c reactive protein"]),
        Self("High-sensitivity CRP","This version of the C-reactive protein test detects smaller changes than a standard CRP test. The two tests have different uses.","c-reactive-protein-crp-test",["high sensitivity crp","hs-crp","hscrp","hs crp","crp, high sensitivity","c-reactive protein, cardiac"]),
        Self("Erythrocyte sedimentation rate","ESR measures how quickly red blood cells settle in a tube. It can give a clue about inflammation without showing its cause.","erythrocyte-sedimentation-rate-esr",["esr","sedimentation rate","sed rate","sedimentation rate-westergren"]),
        Self("Immature granulocytes","Young white blood cells that haven’t fully developed. The percentage is their share of white cells. An absolute result is a count.","ency/article/003657.htm",["immature granulocytes, absolute","immature granulocytes (absolute)","immature granulocytes %","immature grans (abs)","immature granulocytes absolute"]),
        Self("Nucleated red blood cells","Young red blood cells that still contain a nucleus. Mature red blood cells have lost this part of the cell.","blood-smear",["nrbc","nrbcs","nucleated rbc","nucleated rbcs","nrbc %","nrbc, absolute"]),
        Self("Reticulocytes","Young red blood cells. Counting them gives a picture of how quickly the body is making new red blood cells.","reticulocyte-count",["retic count","reticulocyte count","reticulocyte %"]),
        Self("Apolipoprotein B","ApoB is a protein on particles that carry cholesterol and other fats through the blood, including LDL.","ency/article/003502.htm",["apob","apo b","apo-b","apolipoprotein b-100"]),
        Self("Lipoprotein (a)","Lp(a) is a type of particle that carries cholesterol in the blood. It is measured separately from LDL cholesterol.","lipoprotein-a-blood-test",["lipoprotein(a)","lp(a)","lp (a)"]),
        Self("Non-HDL cholesterol","The cholesterol left when HDL is subtracted from total cholesterol. It includes LDL and several other types.","cholesterollevelswhatyouneedtoknow.html",["non hdl cholesterol","non-hdl","non hdl","non-hdl-c"]),
        Self("Cholesterol to HDL ratio","Total cholesterol divided by HDL cholesterol. It compares the two values on the same report.",fats,["cholesterol/hdl ratio","total cholesterol/hdl ratio","chol/hdl ratio","chol/hdlc ratio","tc/hdl ratio"])
    ]

    static let hormones:[Self] = [
        Self("Insulin","A hormone made by the pancreas that helps glucose move from the blood into cells for energy.","insulin-in-blood-test",["fasting insulin","insulin, fasting","insulin, serum"]),
        Self("Cortisol","A hormone the adrenal glands make. It helps regulate the response to stress. Its level changes with the time of day.","cortisol-test",["cortisol, am","cortisol, pm","cortisol, morning"]),
        Self("DHEA sulfate","A hormone made mostly by the adrenal glands. The body uses it to make other hormones.","dhea-sulfate-test",["dhea-s","dhea-sulfate","dheas","dehydroepiandrosterone sulfate"]),
        Self("Total testosterone","The amount of testosterone in blood, including both the part attached to proteins and the free part.","testosterone-levels-test",["testosterone, total","testosterone total"]),
        Self("Free testosterone","The testosterone in blood that is not attached to a protein.","testosterone-levels-test",["testosterone, free","testosterone free"]),
        Self("Testosterone","A hormone involved in the growth of bones and muscles and in sexual development. Free and total testosterone measure different amounts.","testosterone-levels-test"),
        Self("Sex hormone binding globulin","SHBG is a protein in blood that attaches to sex hormones, including testosterone and estradiol.","shbg-blood-test",["shbg","sex hormone-binding globulin"]),
        Self("Estradiol","One of the hormones in the estrogen family. Its level can change with age and during a menstrual cycle.","estrogen-levels-test",["e2","estradiol, serum"]),
        Self("Follicle-stimulating hormone","FSH helps eggs mature in the ovaries and supports sperm production in the testicles.","follicle-stimulating-hormone-fsh-levels-test",["fsh","follicle stimulating hormone"]),
        Self("Luteinizing hormone","LH helps trigger the release of an egg from an ovary and signals the testicles to produce testosterone.","luteinizing-hormone-lh-levels-test",["lh"]),
        Self("Progesterone","A hormone that helps prepare the lining of the uterus for pregnancy.","progesterone-test"),
        Self("Prolactin","A hormone made by the pituitary gland. It helps the breasts make milk after childbirth.","prolactin-levels",["prl"]),
        Self("Free T3","T3 is a thyroid hormone. This measures the part of T3 in blood that is not attached to proteins.","triiodothyronine-t3-tests",["t3, free","t3 free","ft3","free triiodothyronine","triiodothyronine (t3), free"]),
        Self("Free T4","T4, also called thyroxine, is a thyroid hormone. This measures the part in blood that is not attached to proteins.","thyroxine-t4-test",["t4, free","t4 free","ft4","free thyroxine","t4,free(direct)","thyroxine (t4) free"]),
        Self("Total T3","The amount of the thyroid hormone T3 in blood, including both free T3 and T3 attached to proteins.","triiodothyronine-t3-tests",["t3, total","triiodothyronine, total"]),
        Self("Total T4","The amount of the thyroid hormone T4 in blood, including both free T4 and T4 attached to proteins.","thyroxine-t4-test",["t4, total","thyroxine, total"])
    ]

    static let urinalysis:[Self] = [
        Self("Urinalysis","A group of tests on urine. A report may describe the sample’s appearance, a test strip and what was seen under a microscope.",urineExam,["ua","urine analysis"]),
        Self("Urine color","The color of the sample. Foods and medicines can affect it.",urineExam,["urine colour","color, urine"]),
        Self("Urine clarity","How clear or cloudy the urine looked. This describes appearance only.",urineExam,["urine appearance","appearance, urine","clarity, urine"]),
        Self("Urine microscopy","A closer look at the sample under a microscope to check for cells, crystals and other particles.",urineExam,["urine microscopic examination","microscopic examination, urine"]),
        Self("Urine red blood cells","Red blood cells seen in a urine sample. The count may be given for one field of view under a microscope.","blood-in-urine",["urine rbc","urine rbcs","rbc in urine","rbc, urine"]),
        Self("Urine white blood cells","White blood cells seen in a urine sample. A microscope count may be given per field of view.",urineExam,["urine wbc","urine wbcs","wbc in urine","wbc, urine","urine leukocytes"]),
        Self("Urine leukocyte esterase","A urine strip test for an enzyme from white blood cells. This is a different check from counting the cells under a microscope.","ency/article/003584.htm",["urine leuk esterase","leukocyte esterase","leukocyte esterase, urine"]),
        Self("Urine bacteria","Whether bacteria were seen in the sample under a microscope. A urine culture is a separate test.",urineExam,["bacteria, urine","urine bacteria count"]),
        Self("Urine epithelial cells","Cells from the surfaces that line parts of the body. The report may describe the type and how many were seen.","epithelial-cells-in-urine",["urine epithelial cells, nonrenal","urine epithelial cells (non renal)","urine squamous epithelial cells"]),
        Self("Urine casts","Tiny tube-shaped particles that form in the kidneys and can be seen in urine under a microscope.","ency/article/003586.htm",["urinary casts","casts, urine"]),
        Self("Urine crystals","Small solid particles that can form when minerals or other substances in urine stick together.","crystals-in-urine",["urinary crystals","crystals, urine"]),
        Self("Urine bilirubin","A test for bilirubin, a substance formed as old red blood cells break down.","bilirubin-in-urine",["bilirubin in urine"]),
        Self("Urine urobilinogen","A test for a substance made as bacteria in the intestines break down bilirubin. Some of it leaves the body in urine.","urobilinogen-in-urine",["urobilinogen","urobilinogen, urine"]),
        Self("Urine creatinine","A measurement of creatinine, a waste product, in urine. Some tests compare another substance with creatinine to account for how concentrated the sample is.","creatinine-test",["creatinine, urine","urinary creatinine","urine creatinine, random"]),
        Self("Urine albumin","A test for a protein called albumin in a urine sample. Some reports call this microalbumin.","microalbumin-creatinine-ratio",["urine microalbumin","microalbumin, urine","albumin, urine"]),
        Self("Urine albumin to creatinine ratio","The amount of albumin compared with creatinine in the same urine sample. The ratio helps account for how concentrated the urine is.","microalbumin-creatinine-ratio",["uacr","urine uacr","urine acr","urine albumin/creatinine ratio","urine microalbumin/creatinine ratio","albumin/creatinine ratio, urine"]),
        Self("Urine pregnancy test","A test for the hormone hCG in a urine sample. The test looks for the hormone at the time the sample was collected.","pregnancy-test",["urine hcg","hcg, urine","pregnancy test, urine","urine pregnancy"])
    ]
}
