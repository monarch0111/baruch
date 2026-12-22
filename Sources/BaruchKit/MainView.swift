import BaruchUI
import SwiftUI

/// The whole window: the saved calls beside a new call, the one in progress or a finished one. A host puts it in its own window.
/// Without `showsCalls` there is no list: one call at a time, for a host that keeps past calls elsewhere.
public struct MainView: View {
    @Bindable private var model: AppModel
    private let showsCalls: Bool

    public init(model: AppModel, showsCalls: Bool = true) { (self.model, self.showsCalls) = (model, showsCalls) }

    public var body: some View {
        content
            .sheet(isPresented: $model.showsHebrewSetup) { HebrewSetupView(model.hebrew, actions: model.hebrewActions) }
            .alert("Delete “\(model.deleting?.title ?? "")”?", isPresented: Binding { model.deleting != nil } set: { if !$0 { model.deleting = nil } },
                   presenting: model.deleting) { call in
                Button("Delete", role: .destructive) { model.delete(call) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Its transcript and notes will be gone for good.") }
            .task { if !model.isUnattended { await model.open() } }
            .defaultAppStorage(HostSettings.defaults)
    }

    @ViewBuilder private var content: some View {
        if showsCalls {
            LibraryView(calls: model.pastCalls, ongoing: model.ongoing, search: $model.search, selection: $model.selection,
                        delete: { model.deleting = model.library.call($0) }) { detail }
        } else {
            SingleCallView { detail }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = model.selection, id == model.ongoing?.id {
            LiveContent(model: model)
        } else if let id = model.selection, let report = model.report(id) {
            CallReportView(report, actions: model.reportActions(id)).id(id)
        } else {
            PreCallView(model.preCall, setup: $model.setup, actions: PreCallActions(
                start: { Task { await model.pressStart() } }, refreshApps: { Task { await model.refresh() } },
                improveHebrew: { model.showsHebrewSetup = true }, fix: { model.fix($0) },
                startMicrophoneOnly: { Task { await model.startMicrophoneOnly() } }))
                .task { if !model.isUnattended { await model.openSetup() } }
                .task { if !model.isUnattended { await model.watchApps() } }
                // Coming back from System Settings or Terminal, where things get fixed.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if !model.isUnattended { Task { await model.refresh(mayAsk: false) } }
                }
        }
    }
}

/// Its own view, so the words arriving during a call don't redraw the rest of the window.
private struct LiveContent: View {
    let model: AppModel

    var body: some View {
        if let call = model.liveCall {
            LivePanelView(call, levels: { model.levels }, actions: model.liveActions)
        }
    }
}
