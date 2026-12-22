import SwiftUI

/// The main window: past calls and search on the left, the selected call (or a new one) on the right.
/// A call in progress stays pinned at the top, so the user can read old calls and come back to it.
public struct LibraryView<Detail: View>: View {
    let calls: [PastCall]
    let ongoing: OngoingCall?
    @Binding var search: String
    @Binding var selection: Set<PastCall.ID>
    let delete: @MainActor (Set<PastCall.ID>) -> Void
    let pointedAt: PastCall.ID?
    let detail: Detail
    @FocusState private var searching: Bool
    @State private var isNarrow = false
    @State private var columns = NavigationSplitViewVisibility.all

    /// `calls` is newest first and already filtered by `search`. An empty `selection` shows the new-call screen.
    /// Selecting `ongoing` uses its id, like any other call. `delete` should ask first, and leave `ongoing` alone.
    /// `pointedAt` is the row that looks as if the pointer were over it, for pictures.
    public init(calls: [PastCall], ongoing: OngoingCall? = nil, search: Binding<String>, selection: Binding<Set<PastCall.ID>>,
                pointedAt: PastCall.ID? = nil, delete: @escaping @MainActor (Set<PastCall.ID>) -> Void, @ViewBuilder detail: () -> Detail) {
        (self.calls, self.ongoing) = (calls, ongoing)
        (self._search, self._selection, self.delete) = (search, selection, delete)
        (self.pointedAt, self.detail) = (pointedAt, detail())
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    if let ongoing { live(ongoing) } else { newCall }
                    searchField
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
                if calls.isEmpty { empty } else { list }
            }
            .toolbar(removing: isNarrow ? .sidebarToggle : nil)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail.toolbar { if isNarrow { ToolbarItem(placement: .navigation) { callsMenu } } }
                .placeToolbar(isNarrow: isNarrow)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < WindowPlace.narrow } action: {
            isNarrow = $0
            columns = $0 ? .detailOnly : .all
        }
        // Of several, those a search hides are let go of, so nobody deletes what they don't see.
        .onChange(of: calls.map(\.id)) { if selection.count > 1 { selection.formIntersection(calls.map(\.id)) } }
        .tint(Theme.accent)
    }

    /// Stands in for the list when there is no room for it.
    private var callsMenu: some View {
        Menu("Calls", systemImage: "list.bullet") {
            if let ongoing { Button("Back to the call") { selection = [ongoing.id] } } else { Button("New call") { selection = [] } }
            Section("Recent calls") {
                ForEach(calls.prefix(8)) { call in Button(call.title) { selection = [call.id] } }
            }
        }
        .help("Calls")
    }

    private func live(_ call: OngoingCall) -> some View {
        Button { selection = [call.id] } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    ListeningIndicator(status: call.status)
                    Spacer()
                    ElapsedTime(clock: call.clock)
                }
                Text(call.title).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                    .writingDirection(strategy: .contentBased)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .card(radius: Theme.innerRadius, fill: selection == [call.id] ? Theme.brandTint : Theme.card,
                  border: selection == [call.id] ? Theme.brandBorder : Theme.border)
            .contentShape(.rect(cornerRadius: Theme.innerRadius))
        }
        .buttonStyle(.plain)
        .keyboardShortcut("l")
        .help("Back to the call (⌘L)")
        .accessibilityAddTraits(selection == [call.id] ? .isSelected : [])
    }

    private var newCall: some View {
        Button { selection = [] } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil").foregroundStyle(Theme.brandText)
                Text("New call").foregroundStyle(Theme.text)
                Spacer()
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12)
            .frame(height: 36)
            .card(radius: Theme.innerRadius, fill: selection.isEmpty ? Theme.brandTint : Theme.card,
                  border: selection.isEmpty ? Theme.brandBorder : Theme.border)
            .contentShape(.rect(cornerRadius: Theme.innerRadius))
        }
        .buttonStyle(.plain)
        .keyboardShortcut("n")
        .help("New call (⌘N)")
        .accessibilityAddTraits(selection.isEmpty ? .isSelected : [])
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("Search calls", text: $search, prompt: Text("Search calls"))
                .textFieldStyle(.plain).font(.system(size: 13))
                .focused($searching)
                .onExitCommand { search = "" }
            if !search.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Theme.fill, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(searching ? Theme.brand : .clear, lineWidth: 1.5) }
        .background { Button("Find") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(groups, id: \.title) { group in
                Section {
                    ForEach(group.calls) { call in
                        row(call)
                            // With several selected it would be unclear which ones it deletes.
                            .modifier(TrashButton(isOffered: selection.count < 2, isPointedAt: call.id == pointedAt) { delete([call.id]) })
                            .listRowBackground(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selection.contains(call.id) ? Theme.brandTint : .clear).padding(.horizontal, 8))
                    }
                } header: {
                    Text(group.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        // The row clicked, or all the selected ones if it is among them.
        .contextMenu(forSelectionType: PastCall.ID.self) { ids in
            if !ids.isEmpty { Button("Delete…", role: .destructive) { delete(ids) } }
        }
        .onDeleteCommand { delete(selection) }
    }

    private func row(_ call: PastCall) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(call.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                .writingDirection(strategy: .contentBased)
            if let snippet = call.snippet {
                highlighted(snippet).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2)
                    .writingDirection(strategy: .contentBased)
            }
            Text(verbatim: callFacts(when(call.date), call.duration, call.appName))
                .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            if let status = call.status {
                Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.brandText).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func highlighted(_ text: String) -> Text {
        var result = AttributedString(text)
        if let range = result.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) {
            result[range].font = .system(size: 12, weight: .semibold)
            result[range].foregroundColor = Theme.text
        }
        return Text(result)
    }

    private var empty: some View {
        Text(search.isEmpty ? String(localized: "Your calls will show up here.") : String(localized: "No calls match “\(search)”."))
            .font(.system(size: 12)).foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.top, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Grouping

    private var groups: [(title: String, calls: [PastCall])] {
        var groups: [(title: String, calls: [PastCall])] = []
        for call in calls {
            let title = groupTitle(call.date)
            if groups.last?.title == title { groups[groups.count - 1].calls.append(call) } else { groups.append((title, [call])) }
        }
        return groups
    }

    private func groupTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        // Ahead of the clock too, or its group would come twice.
        if calendar.isDateInToday(date) || date > Date() { return String(localized: "Today") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        if date > calendar.date(byAdding: .day, value: -7, to: Date())! { return String(localized: "Last 7 days") }
        return date.formatted(.dateTime.month(.wide).year())
    }

    private func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date)
            ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// A trash button on the row under the pointer. VoiceOver has it as an action of every row, the keyboard has the Delete key.
private struct TrashButton: ViewModifier {
    let isOffered: Bool
    let delete: @MainActor () -> Void
    @State private var isPointedAt: Bool

    init(isOffered: Bool, isPointedAt: Bool, delete: @escaping @MainActor () -> Void) {
        (self.isOffered, self.delete) = (isOffered, delete)
        _isPointedAt = State(initialValue: isPointedAt)
    }

    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: Text("Delete…"), delete)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .overlay(alignment: .topTrailing) {
                if isOffered, isPointedAt {
                    Button("Delete…", systemImage: "trash", action: delete)
                        .buttonStyle(IconButtonStyle())
                        .background(Theme.card, in: .circle)
                        .overlay { Circle().strokeBorder(Theme.border) }
                        .help("Delete…")
                        .accessibilityHidden(true)
                }
            }
            .onHover { isPointedAt = $0 }
    }
}

private extension View {
    /// The buttons that send the window to a side of the screen, and back.
    func placeToolbar(isNarrow: Bool) -> some View { modifier(PlaceToolbar(isNarrow: isNarrow)) }
}

private struct PlaceToolbar: ViewModifier {
    let isNarrow: Bool
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItemGroup(placement: .primaryAction) {
                // The screen's sides don't swap in a right-to-left toolbar, so left stays on the left.
                if layoutDirection == .leftToRight { sendLeft; sendRight } else { sendRight; sendLeft }
                if WindowPlace.float.isOnCall { pin }
                if isNarrow {
                    Button("Back to full size", systemImage: "arrow.up.left.and.arrow.down.right") { WindowPlace.restore() }
                        .help("Back to the full window (⌃⌘↑)")
                }
            }
        }
        .toolbar(removing: .title)
    }

    private var pin: some View {
        let isPinned = WindowPlace.float.isPinned
        return Button("Keep above other windows", systemImage: isPinned ? "pin.fill" : "pin") { WindowPlace.float.isPinned.toggle() }
            .help(isPinned ? "Stays above other windows during a call. Click to let them cover it" : "Keep this above other windows during a call")
            .accessibilityAddTraits(isPinned ? .isSelected : [])
    }

    private var sendLeft: some View {
        Button("Send to the left side", systemImage: "rectangle.lefthalf.inset.filled") { WindowPlace.send(to: .left) }
            .help("Make this a strip at the left edge of the screen (⌃⌘←)")
    }

    private var sendRight: some View {
        Button("Send to the right side", systemImage: "rectangle.righthalf.inset.filled") { WindowPlace.send(to: .right) }
            .help("Make this a strip at the right edge of the screen (⌃⌘→)")
    }
}
