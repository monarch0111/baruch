import Foundation

/// Decides from the words alone whether a line might be a question. It costs nothing and takes no time.
///
/// It leans towards yes: a line it lets through goes to Claude, whose answering instructions say to reply
/// `[skip]` when nothing was really asked of the user. A question it misses gets no answer until the user asks.
public enum QuestionDetector {
    /// With `userName`, a line that calls the user by name counts too, as in "Sam, thoughts".
    public static func mightBeQuestion(_ text: String, language: NotesLanguage, userName: String = "") -> Bool {
        question(in: text, language: language, userName: userName) != nil
    }

    /// The part of the text that asks: from the first sentence that might be a question to the last one.
    static func question(in text: String, language: NotesLanguage, userName: String = "") -> String? {
        let all = sentences(in: text)
        let asks = all.map { asks($0, language: language, userName: userName) }
        guard let first = asks.firstIndex(of: true), let last = asks.lastIndex(of: true) else { return nil }
        return all[first...last].joined(separator: " ")
    }

    private static func asks(_ sentence: String, language: NotesLanguage, userName: String) -> Bool {
        let whole = sentence.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacing(filler, with: "").replacing(stutter) { $0.output.1 }
        let sentence = whole.replacing(smallTalk, with: "")
        if sentence != whole, sentence.split(separator: " ").count < 4 { return false }
        if sentence.hasSuffix("?") || sentence.hasSuffix("？") { return !sentence.contains(tagOnly) }
        if calls(userName, in: sentence) { return true }
        // "He asked me why it broke" tells a story, unless it goes on to address the listener.
        if sentence.contains(reported), !sentence.contains(secondPerson) { return false }
        // Calls in Hebrew and Hindi mix in English sentences, so both sets of rules apply there.
        return sentence.contains(english) || (language == .hebrew && sentence.contains(hebrew)) || (language == .hindi && sentence.contains(hindi))
    }

    /// Whether the sentence uses the user's first name for something other than a greeting or thanks.
    private static func calls(_ userName: String, in sentence: String) -> Bool {
        guard let first = userName.lowercased().split(separator: " ").first.map(String.init), first.count > 1,
              !sentence.contains(courtesy) else { return false }
        let name = plainSpelling(first)
        return sentence.split { !$0.isLetter }.contains { plainSpelling(String($0)) == name }
    }

    /// Hebrew names are written with or without vowel letters: נעם and נועם are the same name.
    private static func plainSpelling(_ word: String) -> String {
        guard word.count > 2, let first = word.first, let last = word.last, ("א"..."ת").contains(first) else { return word }
        return "\(first)\(word.dropFirst().dropLast().filter { $0 != "ו" && $0 != "י" })\(last)"
    }

    private static func sentences(in text: String) -> [String] {
        var result: [String] = [], current = ""
        for character in text {
            current.append(character)
            if ".?!。？！।\n".contains(character) { result.append(current); current = "" }
        }
        return (result + [current]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Hesitations that speech recognition writes down: "any update on the, uh, the migration".
    nonisolated(unsafe) private static let filler = /\b(uh|um|uhm|erm|er|אה|אהה|אמ)\b[,.]? ?/.wordBoundaryKind(.simple)
    nonisolated(unsafe) private static let stutter = /\b([\w']+),? \1\b/.wordBoundaryKind(.simple)

    nonisolated(unsafe) private static let courtesy = /\b(hi|hey|hello|morning|thanks|thank you|bye|welcome|היי|הי|שלום|תודה|ביי|להתראות|נעים|יום טוב|नमस्ते|नमस्कार|धन्यवाद|शुक्रिया|हेलो|हाय|बाय)\b/
        .wordBoundaryKind(.simple)

    /// Checks about the call itself, which nobody needs help with.
    nonisolated(unsafe) private static let smallTalk = /\b(can|do) you (hear|see) (me|my|us|the screen)\b|\bhow are you\b|\bhow's it going\b|שומעים אותי|שומע אותי|שומעת אותי|רואים את המסך|מה שלומ|מה נשמע|आवाज़ आ रही|आवाज आ रही|स्क्रीन दिख रही|आप कैसे हैं|कैसे हैं आप|कैसे हो|क्या हाल/

    nonisolated(unsafe) private static let tagOnly = /^((and|so|but|yeah|yes|no|okay|ok|well),? )?(right|okay|ok|yeah|yes|no|really|you know|you know what i mean|make sense|נכון|בסדר|אוקיי|באמת|כן|לא|טוב|ठीक है|सही|हाँ|हां|नहीं|अच्छा|है ना|ना)\?$/

    nonisolated(unsafe) private static let reported = /\b(asked|asks|keeps asking|kept asking|(was|were) like|no idea|no matter|doesn't matter)( me| us| him| her| them)? (what|how|why|when|where|which|who|if|whether)\b|\b(שאל|שאלה|שאלו|שואל|שואלת|שואלים|אשאל|נשאל|לא משנה|אין מה|אין לי מושג|לא (יודע|יודעת|יודעים))\b/
        .wordBoundaryKind(.simple)

    nonisolated(unsafe) private static let secondPerson = /\b(you|your|yours|אתה|אתם|אתן|לך|לכם|שלך|שלכם|אצלך|אצלכם|איתך|איתכם|תוכל|תוכלי|תוכלו|דעתך|דעתכם)\b/
        .wordBoundaryKind(.simple)

    nonisolated(unsafe) private static let english: Regex<AnyRegexOutput> = {
        // "what is" asks; "what I mean" doesn't. So question words need a helper verb or a measuring word after them.
        let helper = "(is|are|was|were|do|does|did|can|could|will|would|should|has|have|had|am|might)(n't)?"
        let you = "(you|your|we|they|he|she|it|i|there|this|that|the|anyone|anybody|someone)"
        let opening = "(?:^|, |\\b(?:and|so|but|okay|ok|well|um|uh|now|then|because|or|just|also|curious|wondering|wonder|asking|question is) )"
        return try! Regex("""
        \\b(what|how|why|when|where|which|who|whose)('s|'re|'d|'ll| \(helper))\\b(?! (why|how|what|when|where)\\b)\
        |\\b(what|which|whose) [a-z]+ (\(helper)) (you|we|they|your)\\b\
        |\\bhow (much|many|long|often|far|soon|big|fast|quickly|well|about|come|comfortable|confident|familiar|early|late|large|hard|difficult) ?([a-z]+ )?([a-z]+ )?(\(helper)|about|you|your)\\b\
        |\(opening)(who|what) [a-z]+s\\b\
        |\\b(what|which|who|where|why|how)\\b(?! (i|we)\\b).*\\b(you|your)\\b|\\bhow come\\b|\\b(curious|maybe you (could|can)|if you don't mind)\\b\
        |\\bnot (\\w+ )?(clear|sure) (on |about )?(how|what|why|which|whether|if)\\b\
        |\\b(what|how) about\\b|\\bwhy not\\b|\\bwhat if\\b\
        |\(opening)(is|are|was|were|do|does|did|can|could|will|would|should|has|have)(n't)? \(you)\\b\
        |\\b(can|could|would|will|do|did|have|are) you (guys |folks |also |maybe |please |possibly |still |already |ever |currently |able |happen |have |mind |think |know |be |tell |share |explain |walk |give |send |support |offer |see )\
        |\\b(tell me|tell us|walk me through|walk us through|talk me through|talk us through|give me (an idea|a sense|an example)|give us (an idea|a sense|an example)|explain to (me|us)|help me understand|help us understand|describe (a|how|your|the)|share (your|how|an example))\\b\
        |\\b(i'm|i am|we're|i was|we were) (just |also |really )?(curious|wondering)\\b|\\b(i|we)('d| would) (love|like|want) to (hear|know|understand)\\b|\\bi wonder (if|whether|what|how)\\b\
        |\\b(any (idea|thoughts|update|updates|news|progress|luck|chance|concerns|objections|questions)|your thoughts|your take|your opinion|your view)\\b|\\blet me know\\b\
        |\\b(i|we)('d| would)? (like|love|want) you to\\b|\\b(let's|let us|to|please) design (a|an|the|something)\\b|^design (a|an|the)\\b|\\bremind me\\b|\\bworks? for you\\b|\\b(my|the|one|another) question (is|would be|for you)\\b|, (right|correct|no|yeah)[.]?$\
        |\\byou('d| would|'re| are) (be )?(okay|ok|fine|good|happy|comfortable) (with|to)\\b|\\beverybody (good|okay|ok|happy) with\\b\
        |\(opening)(why|how|what|who) (that|this|those|these|not|else)\\b(?! (i|we|is how|is why|is what)\\b)
        """).wordBoundaryKind(.simple)
    }()

    nonisolated(unsafe) private static let hebrew: Regex<AnyRegexOutput> = {
        // Spoken Hebrew often marks a question by tone alone, so these also let some statements through.
        let start = "(?:^|, |^(?:אז|ו|אוקיי|רגע|סבבה|נו|תגיד|תגידי) )(?:ו)?(?:אז )?"
        // "מה ש..." means "that which", and "כמה" in mid-sentence usually means "several".
        return try! Regex("""
        \\bו?ש?(האם|למה|מדוע|איך|כיצד|מתי|איפה|היכן|לאן|מאיפה|מאיפו|ממתי|למתי|עד מתי|בשביל מה|איזה|איזו|אילו|באיזה|באיזו|לאיזה|לאיזו|מאיזה|מאיזו)\\b(?! ש[א-ת])\
        |\\bו?(מה|מי|ממה|למי|במה|עם מי|על מה)\\b(?! ש[א-ת])\
        |(^|[,] ?|\\b(אז|ו|אבל|תגיד|תגידי|רגע|אוקיי|ו?ב|ו?ל|ו?מ|על|תוך|עוד|כל|בערך) ?)כמה\\b\
        |\\bכמה (זמן|עולה|זה|כסף|אתם|אתה|את|יעלה|ייקח|לוקח)\\b\
        |\\b(תוכל|תוכלי|תוכלו|תגיד|תגידי|תגידו|תספר|תספרי|תספרו|תסביר|תסבירי|תסבירו|ספר|ספרי|ספרו|תרחיב|תרחיבי|תרחיבו|תפרט|תפרטי|תפרטו|תיתן|תיתני|תיתנו|תן|תני|תנו) (לי|לנו|קצת|בבקשה|על|את|להסביר|לספר|לתת|לשלוח|לפרט|להרחיב|להגיד|לומר|דוגמה)\\b\
        |\\b(תוכל|תוכלי|תוכלו) ל|\\bיש מצב\\b|\\bאו ש?(זה|לא|אתם|אתה|צריך|נשארים)|\\bלא (ברור|הבנתי|ראיתי)( לי| לנו)? (מה|איך|למה|מתי|אם|כמה|איפה)\\b\
        |\\b(אתה|את|אתם|אתן) (יכול|יכולה|יכולים|יכולות|יודע|יודעת|יודעים|חושב|חושבת|חושבים|מוכן|מוכנה|מוכנים|רוצה|רוצים|מעדיף|מעדיפה|מעדיפים|מכיר|מכירה|מכירים|תומכים|עובד|עובדת|עובדים|משתמש|משתמשת|משתמשים|רואה|רואים|מרגיש|מרגישה|מרגישים|בטוח|בטוחה|בטוחים|פנוי|פנויה|פנויים)\\b\
        |\\bו?(יש|היה|הייתה|היו|יהיה) (לך|לכם|לכן|אצלכם|אצלך)\\b\
        |\\bה[א-ת]+ (שלך|שלכם|שלכן) (?!ו)[א-ת]+|\\b(מתאים|מתאימה|נוח|נוחה|אכפת) (לך|לכם|לכן)\\b\
        |\\b(אפשר|ניתן) (ל[א-ת]+|בבקשה)\\b\
        |\\b(אשמח|נשמח|רציתי|רצינו|מעניין אותי|מעניין אותנו|מסקרן אותי) (לשמוע|לדעת|להבין|לשאול|שתספר|שתסביר)\
        |\\b(מה דעתך|מה דעתכם|דעתך|דעתכם)\\b\
        |\\b(יצא|קרה|נראה|ידוע) (לך|לכם|לכן)\\b|\\bיש (עדכון|עדכונים|חדש|סיכוי|אפשרות|דרך|בעיה)\\b|\\bבעד או נגד\\b\
        |\(start)[א-ת]{2,}(תם|תן)\\b\
        |\(start)(קיבל|ניסי|שלח|הספק|עבד|ראי|שמע|בדק|דיבר|חשב|סיימ|הגע|מצא|היי|עשי|הכר|השתמש|קרא|פגש)ת\\b\
        |\(start)(נוכל|תוכל|תוכלי|תוכלו|אתה|את|אתם|אתן) [א-ת]+\
        |\(start)זה (כולל|מתאים|אומר|תומך|עובד|אפשרי|מספיק|בסדר מבחינת)\\b
        """).wordBoundaryKind(.simple)
    }()

    nonisolated(unsafe) private static let hindi: Regex<AnyRegexOutput> = {
        // "क्या" opens most spoken yes-or-no questions, and a question word anywhere usually asks. Spoken Hindi also asks
        // by tone alone, which this can't hear.
        try! Regex("""
        \\b(क्या|क्यों|क्यूँ|क्यूं|कैसे|कैसा|कैसी|कब|कहाँ|कहां|किधर|कौन|कौनसा|कौनसी|किसने|किसको|किसे|किसका|किसकी|किसके|कितना|कितनी|कितने)\\b\
        |\\b(बताइए|बताइये|बताएं|बताएँ|बताओ|बताना|समझाइए|समझाइये|समझाओ)\\b\
        |\\b(बता|समझा|भेज|दिखा) (सकते|सकती|सकोगे|सकोगी|पाएंगे|पाएँगे|पाओगे)\\b\
        |\\bआप(को|की|का|के)? (राय|ख्याल|ख़याल|विचार)\\b|\\bआपको (क्या )?लगता\\b\
        |\\b(है|हैं) ना\\b|\\bठीक रहेगा\\b
        """).wordBoundaryKind(.simple)
    }()
}
