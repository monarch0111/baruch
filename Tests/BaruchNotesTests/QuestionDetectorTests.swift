import Testing
@testable import BaruchNotes

struct QuestionDetectorTests {
    @Test(arguments: [
        "What's your timeline for the rollout", "so how many people are on your team right now",
        "Can you walk me through the pricing?", "Okay. And who owns the data once we sign", "is there a discount for annual plans",
        "I was wondering if the API supports webhooks", "We'd love to hear how you handled the migration",
        "Tell me about a time you disagreed with your manager.", "You support single sign-on, right? I think I saw that.",
        "One thing the drivers asked about, there's no signal up there, so what happens to the app when they lose the connection",
        "So I'd like you to design a URL shortener", "Let's design a chat app.", "Design a parking garage.",
    ])
    func findsEnglishQuestions(text: String) {
        #expect(QuestionDetector.mightBeQuestion(text, language: .english))
    }

    @Test(arguments: [
        "What I like about it is the speed.", "We launched it when the old system failed", "That's how we got here",
        "Yeah, that makes sense", "Can you hear me?", "I sent the report yesterday",
    ])
    func ignoresEnglishStatements(text: String) {
        #expect(!QuestionDetector.mightBeQuestion(text, language: .english))
    }

    @Test(arguments: [
        "כמה זמן לוקח לכם להקים את המערכת", "אז מתי אתם יכולים להתחיל", "אתה יכול לספר לי על הניסיון שלך",
        "יש לכם תמיכה בעברית", "אפשר לקבל הנחה אם נשלם מראש", "ולמה עזבת את העבודה הקודמת", "תוכלי להסביר איך זה עובד",
        "האם המחיר כולל הדרכה", "אשמח לשמוע על הצוות שלכם", "מה דעתך על ההצעה", "how does זה עובד עם ה-API",
        "אנחנו עובדים עם קמיליון המערכת שלכם מתחברת לקמיליון", "יום שני בעשר מתאים לך",
        "היי מה שלומך רציתי לשאול מתי אתם מתחילים",
    ])
    func findsHebrewQuestionsWithoutMarks(text: String) {
        #expect(QuestionDetector.mightBeQuestion(text, language: .hebrew))
    }

    @Test(arguments: [
        "שלחתי את הדוח אתמול", "מה שאמרת נשמע לי הגיוני", "יש לנו כמה לקוחות גדולים בצפון", "אנחנו עובדים עם הספק הזה שנתיים",
        "שומעים אותי", "הפגישה הבאה תהיה ביום שלישי", "מי שרוצה מוזמן להצטרף",
    ])
    func ignoresHebrewStatements(text: String) {
        #expect(!QuestionDetector.mightBeQuestion(text, language: .hebrew))
    }

    @Test(arguments: [
        "क्या आप अगले हफ्ते शुरू कर सकते हैं", "इसमें कितना समय लगेगा", "आपने पिछली नौकरी क्यों छोड़ी", "यह कैसे काम करता है",
        "अपने अनुभव के बारे में बताइए", "आपकी राय क्या है इस प्रस्ताव पर", "डेडलाइन शुक्रवार है ना",
        "what's the budget इस प्रोजेक्ट के लिए", "हमें बजट भेज सकते हैं",
    ])
    func findsHindiQuestionsWithoutMarks(text: String) {
        #expect(QuestionDetector.mightBeQuestion(text, language: .hindi))
    }

    @Test(arguments: [
        "मैंने कल रिपोर्ट भेज दी थी", "अगली मीटिंग मंगलवार को होगी", "हम इस सप्लायर के साथ दो साल से काम कर रहे हैं",
        "नमस्ते, आप कैसे हैं", "आवाज़ आ रही है?",
    ])
    func ignoresHindiStatements(text: String) {
        #expect(!QuestionDetector.mightBeQuestion(text, language: .hindi))
    }

    @Test func splitsHindiSentencesAtTheDanda() {
        #expect(QuestionDetector.question(in: "मैंने कल रिपोर्ट भेज दी। क्या आपने देखी?", language: .hindi) == "क्या आपने देखी?")
    }

    @Test func noticesTheUsersName() {
        func asks(_ text: String, _ name: String, _ language: NotesLanguage = .english) -> Bool {
            QuestionDetector.mightBeQuestion(text, language: language, userName: name)
        }
        #expect(asks("Sam, thoughts", "Sam Reyes"))
        #expect(!asks("Sam, thoughts", ""))
        #expect(!asks("Thanks Sam, that was useful", "Sam Reyes"))
        #expect(!asks("It's the same as before", "Sam Reyes"))
        #expect(asks("נועם משהו להוסיף", "נעם ברק", .hebrew)) // the same name, spelled with a vowel letter
        #expect(!asks("נדבר על זה מחר", "יעל", .hebrew))
    }

    @Test func keepsOnlyTheQuestion() {
        func question(_ text: String) -> String? { QuestionDetector.question(in: text, language: .english) }
        #expect(question("Let's talk money first. What does it cost per van? Because, uh,") == "What does it cost per van?")
        #expect(question("Who owns it? It moved. And is it safe?") == "Who owns it? It moved. And is it safe?")
        #expect(question("It moved.") == nil)
    }

    /// Utterances and labels written by a model that hadn't seen the detector.
    @Test(arguments: [
        (NotesLanguage.english, "tuned", englishTuned), (.english, "fresh", englishFresh),
        (.hebrew, "tuned", hebrewTuned), (.hebrew, "fresh", hebrewFresh),
        (.english, "spoken", englishSpoken), (.hebrew, "spoken", hebrewSpoken),
    ])
    func measure(language: NotesLanguage, set: String, utterances: [(text: String, needsAnswer: Bool)]) {
        let questions = utterances.filter(\.needsAnswer), statements = utterances.filter { !$0.needsAnswer }
        let missed = questions.filter { !QuestionDetector.mightBeQuestion($0.text, language: language) }
        let falseAlarms = statements.filter { QuestionDetector.mightBeQuestion($0.text, language: language) }
        print("DETECTION \(language) \(set): found \(questions.count - missed.count) of \(questions.count) questions, "
            + "\(falseAlarms.count) false alarms in \(statements.count) statements")
        for item in missed { print("  missed: \(item.text)") }
        for item in falseAlarms { print("  false alarm: \(item.text)") }
        // A miss costs the user an answer; a false alarm costs one small hidden Claude call.
        #expect(Double(missed.count) <= 0.1 * Double(questions.count))
        #expect(Double(falseAlarms.count) <= 0.4 * Double(statements.count))
    }
}
