import AppKit
import BaruchUI
import SwiftUI

/// Invented calls, people and numbers.
@MainActor enum Samples {
    static let now = Date()
    static func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    static func day(_ offset: Int, _ hour: Int, _ minute: Int) -> Date {
        let calendar = Calendar.current
        let base = calendar.date(byAdding: .day, value: offset, to: now)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)!
    }

    static let host = Brand(name: "Sunbird", assistantName: "Sunbird's AI", accent: .init(light: 0xF59E0B, dark: 0xFBBF24),
                            mark: NSImage(systemSymbolName: "bird.fill", accessibilityDescription: nil))

    // MARK: Before a call

    static let apps = [
        MeetingApp(id: "chrome", name: "Google Chrome", icon: icon("/Applications/Google Chrome.app"), windows: [
            .init(id: "w1", title: "Meet - Checkout redesign"),
            .init(id: "w2", title: "Inbox - Mail"),
        ]),
        MeetingApp(id: "facetime", name: "FaceTime", icon: icon("/System/Applications/FaceTime.app"), windows: [.init(id: "w3", title: "FaceTime")]),
        MeetingApp(id: "safari", name: "Safari", icon: icon("/Applications/Safari.app"), windows: []),
    ]

    static func icon(_ path: String) -> NSImage? {
        FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
    }

    static let account = ClaudeAccount.signedIn(name: "dana@example.com", detail: "Max")
    static let backgroundEnglish = "Call with Maya and Tom about the new checkout. Beta had 340 users; conversion went from 2.1% to 2.8%."
    static let backgroundHebrew = "שיחה עם מאיה ותומר על ה-checkout החדש. בבטא היו 340 משתמשים, וההמרה עלתה מ-2.1% ל-2.8%."

    // MARK: Live, English

    static let transcriptEnglish: [TranscriptLine] = lines([
        (.them, "Thanks for joining. I went through the beta numbers last night and they look better than I expected."),
        (.me, "Good. Anything you want to dig into before we talk about dates?"),
        (.them, "Mostly the mobile flow. People drop off at the address step."),
        (.them, "Tom thinks it's the postcode lookup."),
        (.me, "We saw that too. The lookup times out on slow connections, so we're going to let people type the address by hand."),
        (.them, "That works for me. Let's keep the old checkout running next to it for two weeks, then."),
        (.me, "Agreed. Two weeks side by side."),
        (.them, "So how did conversion change in the beta, and do you think it holds for all customers?"),
    ], pendingLast: false)

    static let question = "How did conversion change in the beta, and do you think it holds for all customers?"
    static let answer = "It went from 2.1% to 2.8% across 340 beta users. They signed up for the beta themselves, so I'd expect a smaller gain for everyone. Two weeks side by side will tell us."

    static let notes = LiveNotes(
        followUps: [
            "What drop-off at the address step would be acceptable at launch?",
            "Who decides at the end of the two weeks if we switch everyone over?",
            "Does the postcode lookup fail in specific countries?",
        ],
        summary: "- Beta: numbers are better than expected\n- Mobile: people drop off at the address step\n- Likely cause: postcode lookup times out on slow connections",
        decisions: ["Run the old and new checkout side by side for two weeks.", "Let people type their address by hand."])

    // MARK: Live, Hebrew

    static let transcriptHebrew: [TranscriptLine] = lines([
        (.them, "תודה שהצטרפתם. עברתי אתמול על הנתונים של הבטא והם נראים טוב ממה שציפיתי."),
        (.me, "מעולה. יש משהו שתרצי לבדוק לפני שמדברים על תאריכים?"),
        (.them, "בעיקר ה-flow במובייל. אנשים נוטשים בשלב הכתובת."),
        (.them, "Tom חושב שזה בגלל ה-API של המיקוד."),
        (.me, "גם אנחנו ראינו את זה. יש timeout בחיבורים איטיים, אז נאפשר להקליד כתובת ידנית."),
        (.them, "מתאים לי. אז בואו נריץ את שתי הגרסאות במקביל שבועיים."),
        (.me, "OK."),
        (.them, "אז איך השתנתה ההמרה בבטא, ומה לגבי מעבר ל-PostgreSQL 17 לפני ההשקה?"),
    ], pendingLast: false, language: .hebrew)

    static let questionHebrew = "איך השתנתה ההמרה בבטא, ומה לגבי מעבר ל-PostgreSQL 17 לפני ההשקה?"
    static let answerHebrew = "ההמרה עלתה מ-2.1% ל-2.8% אצל 340 משתמשים. את המעבר ל-PostgreSQL 17 הייתי משאיר לאחרי ההשקה, כדי לא לשנות שני דברים בבת אחת."

    static let notesHebrew = LiveNotes(
        followUps: [
            "איזה אחוז נטישה בשלב הכתובת ייחשב סביר בהשקה?",
            "מי מחליט בסוף השבועיים אם מעבירים את כולם?",
            "Tom, האם ה-API של המיקוד נכשל רק במדינות מסוימות?",
        ],
        summary: "- בטא: הנתונים טובים מהצפוי\n- מובייל: אנשים נוטשים בשלב הכתובת\n- Timeout: ה-API של המיקוד נכשל בחיבורים איטיים",
        decisions: ["להריץ את ה-checkout הישן והחדש במקביל שבועיים.", "Checkout ידני: לאפשר הקלדת כתובת בלי חיפוש מיקוד."])

    /// The same lines, timed from when the report says the call began.
    static func timed(_ lines: [TranscriptLine], from start: Date) -> [TranscriptLine] {
        lines.enumerated().map { i, line in TranscriptLine(side: line.side, time: start.addingTimeInterval(Double(i) * 47), text: line.text, language: line.language) }
    }

    private static func lines(_ source: [(Side, String)], pendingLast: Bool, language: SpokenLanguage? = nil) -> [TranscriptLine] {
        source.enumerated().map { i, line in
            TranscriptLine(side: line.0, time: ago(Double(source.count - i) * 47), text: line.1, isFinal: !(pendingLast && i == source.count - 1), language: language)
        }
    }

    /// People switch language mid-call.
    static let transcriptMixed: [TranscriptLine] = lines([
        (.them, "Hi, can you hear me? I only have twenty minutes today."),
        (.me, "Yes, all good. Let's start with the beta numbers."),
        (.them, "רגע, Tom הצטרף. אפשר לעבור לעברית?"),
        (.me, "בטח. ההמרה עלתה מ-2.1% ל-2.8% ב-checkout החדש."),
        (.them, "Postgres 17 כבר רץ ב-production?"),
        (.me, "עוד לא, רק ב-staging."),
        (.them, "OK, back to English for Maya. She asked about the word שלום in the welcome screen."),
        (.me, "We'll keep it. It tested well."),
    ], pendingLast: false)

    static let shareSources = [
        ShareSource(id: "s1", name: "Checkout results - Keynote", kind: .window),
        ShareSource(id: "s2", name: "Terminal", kind: .window),
        ShareSource(id: "d1", name: "Built-in Display", kind: .display),
    ]

    static let earlierAnswer = SuggestedAnswer(question: "Is anything blocking the mobile release?",
                                               text: "Only the address step. Typing it by hand removes the dependency on the postcode lookup.", state: .done)

    static let designHints = SuggestedAnswer(question: "So I'd like you to design a URL shortener, something like Bitly.", text: "hints", state: .done, hints: [
        .init("Ask: how many links a month, and do they expire?", isCovered: true),
        .init("Store short code and long URL in Postgres, code as primary key", isCovered: true),
        .init("Same code twice: the insert fails, so retry with a salt"),
        .init("Or hand each server a range of IDs, so codes never collide"),
        .init("Cache hot links in Redis, since reads far outnumber writes"),
        .init("Let the CDN answer redirects for links that go viral"),
    ])

    static func live(_ language: SpokenLanguage = .english, status: CallStatus = .listening, answers: [SuggestedAnswer]? = nil,
                     notes: LiveNotes? = nil, problems: [Problem] = [], sharing: String? = nil,
                     setting: LanguageSetting? = nil, detecting: Bool = false, transcript: [TranscriptLine]? = nil) -> LiveCall {
        let hebrew = language == .hebrew
        let latest = SuggestedAnswer(question: hebrew ? questionHebrew : question, text: hebrew ? answerHebrew : answer, state: .done)
        return LiveCall(title: hebrew ? "Zoom · סקירת checkout" : "Google Chrome · Meet - Checkout redesign", language: setting ?? (hebrew ? .hebrew : .english), detectedLanguage: detecting ? nil : language, status: status,
                        clock: CallClock(accumulated: 754, runningSince: status == .listening ? now : nil),
                        answers: answers ?? (hebrew ? [latest] : [earlierAnswer, latest]),
                        notes: notes ?? (hebrew ? notesHebrew : Samples.notes), notesUpdatedAt: notes == nil ? ago(70) : nil, hasClaude: !problems.contains(.claudeNotLoggedIn),
                        transcript: transcript ?? (hebrew ? transcriptHebrew : transcriptEnglish),
                        shareSources: shareSources, sharingID: sharing, problems: problems)
    }

    /// The same talk around a table: everyone is on the microphone.
    static func room(_ reason: MicrophoneOnly) -> LiveCall {
        edited(live()) {
            $0.title = "Conversation with Maya and Tom"
            $0.microphoneOnly = reason
            for i in $0.transcript.indices where $0.transcript[i].side == .them {
                $0.transcript[i].speaker = i == 3 ? "Someone" : i > 4 ? "Maya" : "Speaker 2"
            }
        }
    }

    static func lookingUp(_ lookups: [LookedUp], answers: [SuggestedAnswer]? = nil) -> LiveCall {
        edited(live(answers: answers)) { $0.lookupPlaces = .init(accounts: true, web: true); $0.lookups = lookups }
    }

    static let foundInAccounts = LookedUp(query: "price per seat agreed with Maya", facts: [
        .init(text: "42 dollars a seat for 120 seats, fixed until March 31.", source: "Gmail: Renewal terms"),
        .init(text: "The Leeds pilot starts on February 2 with 14 users.", source: "Calendar: Leeds pilot kickoff"),
    ])
    static let files = [AttachedFile(name: "Renewal offer 2027.pdf"), AttachedFile(name: "הצעת מחיר לידס.docx", state: .ready(note: nil))]
    static let foundInFiles = LookedUp(query: "notice period for ending the contract", place: .files, facts: [
        .init(text: "Either side can end it with 60 days' written notice.", source: "Renewal offer 2027.pdf, page 14"),
    ])
    static let foundOnWeb = LookedUp(query: "latest stable Swift release", place: .web, facts: [
        .init(text: "Swift 6.4 came out on September 15, 2026.", source: "swift.org"),
    ])
    static let foundHebrew = LookedUp(query: "מחיר למשתמש שסוכם עם מאיה", facts: [
        .init(text: "42 דולר למשתמש ל-120 משתמשים, קבוע עד 31 במרץ.", source: "Gmail: Renewal terms"),
    ])

    static let levels = AudioLevels(me: 0.002, them: 0.09)

    // MARK: After a call

    static let report = CallReport(
        title: "Checkout redesign review", appName: "Google Chrome", date: day(0, 10, 0), duration: 1930,
        summary: "Dana, Maya and Tom reviewed the beta of the new checkout, which did better than expected.\n- Conversion went from 2.1% to 2.8% across 340 users\n- On mobile, people drop off at the address step, where the postcode lookup times out on slow connections\n- Still open: who decides on the full switch after two weeks",
        decisions: ["Run the old and new checkout side by side for two weeks.", "Let people type their address by hand.", "Leave the database upgrade until after launch."],
        actionItems: [
            ActionItem(task: "Add manual address entry to the mobile checkout", owner: "Tom", due: "Thursday"),
            ActionItem(task: "Share the beta numbers split by country", owner: "Me"),
            ActionItem(task: "Find out why the postcode lookup times out on slow connections"),
        ],
        transcript: timed(transcriptEnglish, from: day(0, 10, 0)))

    static let reportHebrew = CallReport(
        title: "סקירת ה-checkout החדש", appName: "Zoom", date: day(0, 9, 0), duration: 1500,
        summary: "דנה, מאיה ו-Tom עברו על הבטא של ה-checkout החדש, שהצליחה מהצפוי.\n- ההמרה עלתה מ-2.1% ל-2.8% אצל 340 משתמשים\n- במובייל אנשים נוטשים בשלב הכתובת, שבו ה-API של המיקוד מחזיר timeout\n- עדיין פתוח: מי מחליט על המעבר המלא",
        decisions: ["להריץ את ה-checkout הישן והחדש במקביל שבועיים.", "לאפשר הקלדת כתובת ידנית.", "PostgreSQL 17: דוחים את השדרוג לאחרי ההשקה."],
        actionItems: [
            ActionItem(task: "להוסיף הקלדת כתובת ידנית ל-checkout במובייל", owner: "Tom", due: "יום חמישי"),
            ActionItem(task: "לשתף את נתוני הבטא לפי מדינה", owner: "אני"),
            ActionItem(task: "לבדוק למה ה-API של המיקוד מחזיר timeout"),
        ],
        transcript: timed(transcriptHebrew, from: day(0, 9, 0)))

    static func edited<T>(_ value: T, _ change: (inout T) -> Void) -> T {
        var copy = value
        change(&copy)
        return copy
    }

    // MARK: History

    static let history = [
        PastCall(id: report.id, title: "Checkout redesign review", appName: "Google Chrome", date: day(0, 10, 0), duration: 1930),
        PastCall(id: reportHebrew.id, title: "סקירת ה-checkout החדש", appName: "Zoom", date: day(0, 9, 0), duration: 1500),
        PastCall(title: "Interview: backend engineer", appName: "Zoom", date: day(-1, 15, 30), duration: 2700, status: "Final notes not written"),
        PastCall(title: "Weekly planning", appName: "Slack", date: day(-1, 9, 30), duration: 1680),
        PastCall(title: "שיחה עם ספק הדפוס", appName: "FaceTime", date: day(-4, 12, 0), duration: 840),
        PastCall(title: "Conference talk rehearsal", appName: "Microsoft Teams", date: day(-5, 17, 0), duration: 3720),
        PastCall(title: "Budget for next year", appName: "Zoom", date: day(-38, 11, 0), duration: 3600),
    ]

    static let searchResults = [
        PastCall(id: report.id, title: "Checkout redesign review", appName: "Google Chrome", date: day(0, 10, 0), duration: 1930,
                 snippet: "Tom thinks it's the postcode lookup."),
        PastCall(title: "Weekly planning", appName: "Slack", date: day(-1, 9, 30), duration: 1680,
                 snippet: "Postcode service contract ends in March, we should compare two others."),
    ]

    // MARK: Kept by a host

    static let hosted = edited(CallReport(title: "Checkout redesign review", appName: "", date: day(0, 10, 0), duration: nil, transcript: timed(transcriptEnglish, from: day(0, 10, 0)))) {
        $0.markdown = """
            **Topics discussed:**
            - **Beta results**: 340 people joined, and *one step* made most of the difference.
              - Drop-off at the address form fell from 12% to 9.9%.
            - **Leeds pilot**: starts on February 2nd if support is ready.

            ## Action items
            1. Maya sends the numbers by Thursday.
            2. Tom checks `postcode` lookups with [the vendor](https://example.com).

            | Who | By when |
            |---|---|
            | Maya | Thursday |
            """
        $0.translation = .init(languageCode: "he")
        $0.questions = [.init(id: 0, question: "Who sends the numbers?", answer: "**Maya**, by Thursday.", state: .done),
                        .init(id: 1, question: "And when does the pilot start?", answer: "On February 2nd, if", state: .writing),
                        .init(id: 2, question: "What did the vendor say?", state: .failed("No answer came back. Try again in a moment."))]
    }

    static let hostedHebrew = edited(hosted) {
        ($0.id, $0.title) = (UUID(), "סקירת תהליך התשלום")
        $0.markdown = """
            ## נושאים שעלו
            - **תוצאות הבטא**: 340 משתתפים, והשלב של Checkout קוצר.
            - Postgres זה בסדר, לא מחליפים.

            ## משימות
            1. מאיה שולחת את המספרים עד יום חמישי.
            """
        $0.transcript = timed(transcriptHebrew, from: $0.date)
        $0.translation = .init(languageCode: "en")
    }
}
