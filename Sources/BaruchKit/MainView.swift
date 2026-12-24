import BaruchUI
import SwiftUI

/// The whole window: the saved calls beside a new call, the one in progress or a finished one. A host puts it in its own window.
public struct MainView: View {
    @Bindable private var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        LibraryView(calls: model.pastCalls, ongoing: model.ongoing, search: $model.search, selection: $model.selected,
                    delete: { model.askToDelete($0) }) { detail }
            .sheet(isPresented: $model.showsHebrewSetup) { HebrewSetupView(model.hebrew, actions: model.hebrewActions) }
            .sheet(isPresented: $model.showsHindiSetup) { HebrewSetupView(model.hindi, actions: model.hindiActions) }
            .alert(question, isPresented: Binding { model.deleting != nil } set: { if !$0 { model.deleting = nil } },
                   presenting: model.deleting) { calls in
                Button("Delete", role: .destructive) { model.delete(calls.ids) }
                Button("Cancel", role: .cancel) {}
            } message: { calls in
                Text(verbatim: model.consequence(of: calls.ids.count))
            }
            .task { if !model.isUnattended { await model.open() } }
            .defaultAppStorage(HostSettings.defaults)
    }

    private var question: LocalizedStringKey {
        guard let calls = model.deleting, calls.ids.count > 1 else { return "Delete “\(model.deleting?.title ?? "")”?" }
        return "Delete \(calls.ids.count) calls?"
    }

    @ViewBuilder private var detail: some View {
        if model.selected.count > 1 {
            SelectedCallsView(count: model.selected.count, problem: model.deleteProblem.map(Problem.other)) { model.askToDelete(model.selected) }
        } else if let id = model.selection, id == model.ongoing?.id {
            LiveContent(model: model)
        } else if let id = model.selection, let report = model.report(id) {
            CallReportView(report, actions: model.reportActions(id)).id(id)
                // Each call as it is opened, one that was just recorded once it is in the host's list.
                .task(id: model.hostCalls?.call(id)?.id) { if let calls = model.hostCalls, calls.call(id) != nil { calls.actions.open(id) } }
        } else {
            PreCallView(model.preCall, setup: $model.setup, actions: PreCallActions(
                start: { Task { await model.pressStart() } }, refreshApps: { Task { await model.refresh() } },
                improveHebrew: { model.showsHebrewSetup = true }, fix: { model.fix($0) },
                startMicrophoneOnly: { Task { await model.startMicrophoneOnly() } }, files: model.isLive ? nil : model.fileActions, typeBackground: { model.typeBackground($0) },
                improveHindi: { model.showsHindiSetup = true }))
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
