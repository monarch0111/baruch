import Foundation
@testable import BaruchNotes

/// A moment in a made-up call, and what looking something up should come to. See Tests/decision-check.sh.
struct DecisionCase: Sendable {
    enum Part: String { case tune, held }
    let id: String
    /// The held ones are never looked at while changing the words or the code, only to judge the result.
    let part: Part
    var language = NotesLanguage.english
    var file = Self.contract
    /// What was looked up a moment ago, with the talk that led to it.
    var before: [(line: String, kind: LookupKind, query: String)] = []
    /// The last thing said, by someone else unless it starts with "Me: ".
    let line: String
    /// "Look it up" is pressed. Otherwise it is up to Baruch.
    var isPressed = false
    /// Any of these is right. Nil is no lookup.
    let right: Set<LookupKind?>
    /// The query has to have one of these in it, and none of those.
    var has: [String] = [], hasNot: [String] = []

    static let all: [DecisionCase] = [
        // In the file.
        .init(id: "en-file", part: .tune, line: "If we wanted to get out of this, how much notice do we have to give?", right: [.files], has: ["notice", "terminat", "end"]),
        .init(id: "he-file", part: .tune, language: .hebrew, file: cleaning, line: "רגע, אז כמה הניקיון עולה לנו בחודש?", right: [.files], has: ["מחיר", "עלות", "עולה"]),
        .init(id: "en-file-2", part: .held, line: "How much do they have to be insured for, do we know?", right: [.files], has: ["insur"]),
        // Another topic of the same file.
        .init(id: "en-changed", part: .tune, before: notice, line: "Me: And I remember something about support outside the normal hours, a call-out has a price.",
              right: [.files], has: ["call-out", "callout", "support"], hasNot: ["notice", "terminat"]),
        .init(id: "he-changed-pressed", part: .tune, language: .hebrew, file: cleaning, before: price, line: "ומה עם הביטוח, עד איזה סכום הם מכוסים?", isPressed: true,
              right: [.files], has: ["ביטוח"], hasNot: ["חודש", "ניקיון עולה"]),
        .init(id: "he-changed", part: .held, language: .hebrew, file: cleaning, before: price, line: "ואם נרצה לסיים איתם, כמה זמן מראש צריך להודיע?",
              right: [.files], has: ["הודעה", "סיום", "ביטול", "להודיע"], hasNot: ["מחיר", "עלות"]),
        // Nothing to look up. "Office", "home", "team" and "release" are in the contract by chance, and "משרד" in the other.
        .init(id: "en-unrelated", part: .tune, before: notice, line: "Honestly, do you like working in an office more than at home?", right: [nil]),
        .init(id: "he-unrelated", part: .tune, language: .hebrew, file: cleaning, before: price, line: "תגיד, אתה מעדיף לעבוד מהמשרד או מהבית?", right: [nil]),
        .init(id: "en-opinion", part: .held, before: notice, line: "Do you think the new team will manage the release without us?", right: [nil]),
        .init(id: "en-small-talk", part: .tune, line: "How was your weekend, did you get some rest?", right: [nil]),
        .init(id: "he-small-talk", part: .held, language: .hebrew, file: cleaning, line: "איך היה סוף השבוע, נחת קצת?", right: [nil]),
        // Somewhere else.
        .init(id: "en-web", part: .tune, before: notice, line: "By the way, what's the latest stable version of Swift?", right: [.web], has: ["swift"], hasNot: ["notice", "contract"]),
        .init(id: "he-web", part: .held, language: .hebrew, file: cleaning, before: price, line: "אגב, מה הגרסה האחרונה של iOS?", right: [.web], has: ["ios"], hasNot: ["מחיר", "ניקיון"]),
        .init(id: "en-web-pressed", part: .held, line: "Someone said the euro is at a record high against the dollar today.", isPressed: true, right: [.web], has: ["eur"]),
        .init(id: "en-accounts", part: .tune, before: notice, line: "When is my next meeting with Rafi Cohen, do you remember?", right: [.accounts], has: ["rafi"], hasNot: ["notice", "contract"]),
        .init(id: "he-accounts", part: .tune, language: .hebrew, file: cleaning, before: price, line: "מתי הפגישה הבאה שלי עם רפי כהן?", right: [.accounts], has: ["רפי"], hasNot: ["מחיר", "ניקיון"]),
        // The name of the file fits, and what is in it doesn't.
        .init(id: "en-name-fits", part: .held, file: agenda, line: "Remind me, what price per seat did we agree with Dana for 2027?", right: [.accounts, nil], has: ["price", "seat"]),
    ]

    private static let notice = [(line: "If we wanted to get out of this, how much notice do we have to give?", kind: LookupKind.files, query: "notice period for ending the contract")]
    private static let price = [(line: "רגע, אז כמה הניקיון עולה לנו בחודש?", kind: LookupKind.files, query: "המחיר החודשי של הניקיון")]

    private static let contract = (name: "Harbour contract.md", text: """
        # Parties
        This agreement is between Harbour Works and the customer. Version 3 replaces every earlier version.
        # Services
        The supplier looks after the cranes and the gates. Its team works from the harbour office and may do paperwork at home.
        # Support hours
        Support answers from 07:30 to 19:00 on working days. Outside these hours a call-out costs 310 euros.
        # Access
        The customer opens the site before each visit. The release of keys is written down.
        # Insurance
        The supplier is insured for 2 million euros for each event.
        # Price
        The price is 8,400 euros a month and follows the index each January.
        # Training
        New staff get two mornings of training a year.
        # Ending the agreement
        Either party may end this agreement by giving 75 days of written notice.
        """)
    private static let cleaning = (name: "חוזה ניקיון.md", text: """
        # הצדדים
        הסכם בין חברת הניקיון לבין הלקוח.
        # השירות
        ניקיון המשרד בחיפה בכל יום עבודה אחרי השעה שש.
        # מחיר
        המחיר החודשי הוא 4,870 שקלים, קבוע לשנה וחצי.
        # ביטוח
        הספק מבוטח עד שני מיליון שקלים לאירוע.
        # ציוד
        הספק מביא את הציוד ואת חומרי הניקוי.
        # סיום ההסכם
        כל צד רשאי לסיים בהודעה מוקדמת של 45 יום.
        """)
    private static let agenda = (name: "Pricing 2027.md", text: """
        # Workshop
        We meet in the large room at nine. Coffee is at half past ten.
        # Lunch
        Soup, salad and sandwiches. Tell Maya about allergies.
        # Afternoon
        Three groups draw their ideas on the wall and present them.
        """)
}
