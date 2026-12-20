import SwiftUI

/// Content for `MenuBarExtra` with `.menuBarExtraStyle(.window)`.
public struct MenuBarView: View {
    public struct Actions {
        var start, stop, togglePanel, openMain, quit: @MainActor () -> Void
        var pause, resume: (@MainActor () -> Void)?
        var open: @MainActor (PastCall.ID) -> Void

        /// `start` takes notes for the detected app, or opens the new-call screen when there is none.
        /// Without `pause` and `resume` there is no Pause button.
        public init(start: @escaping @MainActor () -> Void, stop: @escaping @MainActor () -> Void, togglePanel: @escaping @MainActor () -> Void,
                    openMain: @escaping @MainActor () -> Void, quit: @escaping @MainActor () -> Void, open: @escaping @MainActor (PastCall.ID) -> Void,
                    pause: (@MainActor () -> Void)? = nil, resume: (@MainActor () -> Void)? = nil) {
            (self.start, self.pause, self.resume, self.stop) = (start, pause, resume, stop)
            (self.togglePanel, self.openMain, self.quit, self.open) = (togglePanel, openMain, quit, open)
        }
    }

    let call: LiveCall?
    let detectedApp: MeetingApp?
    let recent: [PastCall]
    let panelVisible: Bool
    let actions: Actions

    public init(call: LiveCall?, detectedApp: MeetingApp?, recent: [PastCall], panelVisible: Bool, actions: Actions) {
        (self.call, self.detectedApp, self.recent, self.panelVisible, self.actions) = (call, detectedApp, recent, panelVisible, actions)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group { if let call { current(call) } else { idle } }.padding(12)
            if !recent.isEmpty {
                divider
                SectionLabel("Recent calls").padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
                ForEach(recent.prefix(3)) { past in
                    Button { actions.open(past.id) } label: {
                        Text(past.title).lineLimit(1).writingDirection(strategy: .contentBased)
                        Spacer(minLength: 12)
                        Text(past.date, format: .dateTime.day().month(.abbreviated)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 2)
            }
            divider.padding(.vertical, 6)
            VStack(spacing: 0) {
                Button { actions.openMain() } label: { Text("Open Baruch"); Spacer(); shortcut("⌘O") }.keyboardShortcut("o")
                Button { actions.quit() } label: { Text("Quit Baruch"); Spacer(); shortcut("⌘Q") }.keyboardShortcut("q")
            }
            .padding(.horizontal, 6).padding(.bottom, 6)
        }
        .buttonStyle(MenuRowStyle())
        .frame(width: 320)
        .background(Theme.card)
        .tint(Theme.accent)
    }

    private var divider: some View { Divider().overlay(Theme.border) }
    private func shortcut(_ keys: String) -> some View { Text(keys).foregroundStyle(Theme.muted).accessibilityHidden(true) }

    private func current(_ call: LiveCall) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ListeningIndicator(status: call.status)
                Spacer()
                ElapsedTime(clock: call.clock)
            }
            Text(call.title).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            HStack(spacing: 6) {
                if call.status == .paused, let resume = actions.resume {
                    Button("Resume", systemImage: "play.fill", action: resume).buttonStyle(PillButtonStyle(kind: .primary))
                } else if let pause = actions.pause {
                    Button("Pause", systemImage: "pause.fill", action: pause).buttonStyle(PillButtonStyle())
                        .disabled(call.status != .listening)
                }
                Button("Stop", systemImage: "stop.fill", action: actions.stop).buttonStyle(PillButtonStyle())
                    .disabled(call.status == .preparing || call.status == .finishing)
                Spacer()
                Button(panelVisible ? "Hide panel" : "Show panel", action: actions.togglePanel).buttonStyle(PillButtonStyle(kind: .quiet))
            }
        }
        .padding(.horizontal, 4)
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let detectedApp { AppIcon(app: detectedApp, size: 28) } else { MarkTile(size: 28) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(detectedApp.map { "On a call in \($0.name)?" } ?? "Not listening")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(detectedApp == nil ? "Notes from your calls stay on this Mac." : "It just started using the microphone.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Button(action: actions.start) {
                Text(detectedApp == nil ? "New call…" : "Start listening").frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(kind: detectedApp == nil ? .secondary : .primary))
        }
        .padding(.horizontal, 4)
    }
}

private struct MenuRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) { configuration.label }
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(hovering ? Theme.fill : .clear, in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}
