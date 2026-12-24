import BaruchUI
import SwiftUI

/// The pictures in the README: one invented call, during and after. `swift run ui-demo --shots docs/images readme-` draws them again.
@MainActor enum ReadmeShots {
    static let screens: [Screen] = [
        Screen("readme-question", 760, 650, chrome: true) { Window(isLive: true) },
        Screen("readme-notes", 760, 690, chrome: true) { Window(isLive: false) },
    ]

    private static let title = "Renewal with Harbor Books"
    private static let began = Samples.day(0, 10, 0)

    private static let transcript = Samples.timed([
        TranscriptLine(side: .them, time: began, text: "We're happy with the pilot, so this is mostly about the renewal.", speaker: "Maya"),
        TranscriptLine(side: .me, time: began, text: "Great. Is it still about 120 people?"),
        TranscriptLine(side: .them, time: began, text: "Yes, 120. Before I take it to finance: what price per seat did we agree on, and how long does it hold?", speaker: "Maya"),
    ], from: Samples.ago(141))

    private static let facts = LookedUp(query: "Harbor Books renewal: price, seats and dates", place: .call, facts: [
        .init(text: "You offered 42 dollars a seat for 120 seats, fixed until March 31.", source: "Gmail: Renewal terms, Dec 9"),
        .init(text: "Maya asked for a security summary before signing. It hasn't been sent.", source: "Gmail: Re: Renewal terms, Dec 14"),
        .init(text: "Last time you agreed that training is included for new teams.", source: "Call: Pilot review, Dec 2"),
    ])

    private static let call = Samples.edited(Samples.live(answers: [
        SuggestedAnswer(question: "What price per seat did we agree on, and how long does it hold?",
                        text: "42 dollars a seat for 120 seats, and the price is fixed until March 31. Training for new teams is included.", state: .done),
    ], notes: LiveNotes(followUps: ["Who signs on your side, and by when?", "Do you need the security summary before finance looks at it?"],
                        summary: "- Pilot: they're happy with it\n- Renewal: still about 120 people"), transcript: transcript)) {
        $0.title = "Zoom · \(title)"
        $0.clock = CallClock(accumulated: 186, runningSince: Samples.now)
        $0.lookupPlaces = .init(accounts: true, web: true)
        $0.lookups = [facts]
    }

    private static let report = Samples.edited(CallReport(
        title: title, appName: "Zoom", date: began, duration: 1330,
        summary: "Harbor Books wants to renew for 120 people after a good pilot. Maya takes the offer to finance on Monday.\n- The price stays at 42 dollars a seat if they sign by March 31\n- Finance needs the security summary first\n- The Leeds team would join in February",
        decisions: ["Renew for 120 seats at 42 dollars a seat.", "Training for new teams is included."],
        actionItems: [
            ActionItem(task: "Send Maya the security summary", owner: "Me", due: "Today"),
            ActionItem(task: "Take the offer to finance", owner: "Maya", due: "Monday"),
            ActionItem(task: "Send the renewal contract with the training terms", owner: "Me", due: "Tuesday"),
            ActionItem(task: "Confirm how many people join from Leeds", owner: "Tom", due: "January 8"),
        ],
        transcript: transcript)) { $0.lookups = [facts] }

    private static let earlier = Samples.history.filter { $0.status == nil && !Calendar.current.isDateInToday($0.date) }

    private struct Window: View {
        let isLive: Bool
        @State private var search = ""
        @State private var selection: Set<PastCall.ID> = [report.id]

        var body: some View {
            LibraryView(calls: isLive ? earlier : [PastCall(id: report.id, title: title, appName: "Zoom", date: began, duration: 1330)] + earlier,
                        ongoing: isLive ? OngoingCall(id: report.id, title: call.title, status: call.status, clock: call.clock) : nil,
                        search: $search, selection: $selection, delete: { _ in }) {
                if isLive {
                    LivePanelView(call, levels: { Samples.levels }, actions: Screens.liveActions)
                } else {
                    CallReportView(report, actions: Screens.reportActions)
                }
            }
        }
    }
}
