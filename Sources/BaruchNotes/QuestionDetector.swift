import Foundation

/// Decides from the words alone whether a line might be a question. It costs nothing and takes no time.
///
/// It leans towards yes: a line it lets through goes to Claude, whose answering instructions say to reply
/// `[skip]` when nothing was really asked of the user. A question it misses gets no answer until the user asks.
public enum QuestionDetector {
    public static func mightBeQuestion(_ text: String, language: NotesLanguage) -> Bool {
        let line = text.lowercased().replacingOccurrences(of: "’", with: "'")
        // Calls in Hebrew mix in English sentences, so both sets of rules apply there.
        return sentences(in: line).contains { whole in
            let sentence = whole.replacing(smallTalk, with: "")
            if sentence != whole, sentence.split(separator: " ").count < 4 { return false }
            if sentence.hasSuffix("?") { return !sentence.contains(tagOnly) }
            // "He asked me why it broke" tells a story, unless it goes on to address the listener.
            if sentence.contains(reported), !sentence.contains(secondPerson) { return false }
            return sentence.contains(english) || (language == .hebrew && sentence.contains(hebrew))
        }
    }

    private static func sentences(in text: String) -> [String] {
        var result: [String] = [], current = ""
        for character in text {
            current.append(character)
            if ".?!\n".contains(character) { result.append(current); current = "" }
        }
        return (result + [current]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Checks about the call itself, which nobody needs help with.
    nonisolated(unsafe) private static let smallTalk = /\b(can|do) you (hear|see) (me|my|us|the screen)\b|\bhow are you\b|\bhow's it going\b|שומעים אותי|שומע אותי|שומעת אותי|רואים את המסך|מה שלומ|מה נשמע/

    nonisolated(unsafe) private static let tagOnly = /^((and|so|but|yeah|yes|no|okay|ok|well),? )?(right|okay|ok|yeah|yes|no|really|you know|you know what i mean|make sense|נכון|בסדר|אוקיי|באמת|כן|לא|טוב)\?$/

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
        |\\b(any idea|any thoughts|your thoughts|your take|your opinion|your view)\\b|\\blet me know\\b
        """).wordBoundaryKind(.simple)
    }()

    nonisolated(unsafe) private static let hebrew: Regex<AnyRegexOutput> = {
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
        |\\b(מה דעתך|מה דעתכם|דעתך|דעתכם)\\b
        """).wordBoundaryKind(.simple)
    }()
}
