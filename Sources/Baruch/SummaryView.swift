import BaruchNotes
import SwiftUI

/// The call so far in a few sentences, then the final notes once it's over.
struct SummaryView: View {
    let session: CallSession

    private var isHebrew: Bool { session.language == .hebrew }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let problem = session.notesProblem ?? session.notes?.notesError?.localizedDescription {
                    Text(problem).foregroundStyle(.red)
                    if session.state == .idle, session.notes != nil, session.finalNotes == nil {
                        Button("Try again") { Task { await session.writeFinalNotes() } }
                    }
                }
                if let final = session.finalNotes {
                    section("Summary", [final.summary], bullets: false)
                    section("Decisions", final.decisions)
                    section("Action items", final.actionItems.map { item in
                        let details = [item.owner, item.due].compactMap { $0 }.joined(separator: ", ")
                        return item.task + (details.isEmpty ? "" : " (\(details))")
                    })
                } else {
                    live
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var live: some View {
        if let notes = session.notes, notes.notes != LiveNotes() {
            section("So far", [notes.notes.summary], bullets: false)
            section("Decisions", notes.notes.decisions)
            section("You could ask", notes.notes.followUps)
        } else if session.state == .listening, session.notesProblem == nil {
            Text("The first summary appears after about a minute.").foregroundStyle(.secondary)
        } else if session.state == .idle, session.lines.isEmpty {
            Text("Start listening to get a running summary of the call.").foregroundStyle(.secondary)
        }
        if session.isWritingFinalNotes {
            status("Writing the final notes…")
        } else if let notes = session.notes, session.state == .listening {
            if notes.isUpdatingNotes { status("Updating…") } else {
                Button("Update now") { Task { await notes.updateNotes() } }
            }
        }
    }

    private func status(_ text: String) -> some View {
        HStack { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
    }

    @ViewBuilder private func section(_ title: String, _ items: [String], bullets: Bool = true) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text(bullets ? "• \(item)" : item)
                        .textSelection(.enabled)
                        .multilineTextAlignment(isHebrew ? .trailing : .leading)
                        .frame(maxWidth: .infinity, alignment: isHebrew ? .trailing : .leading)
                }
            }
        }
    }
}
