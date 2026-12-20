import BaruchUI
import SwiftUI

@main
struct BaruchApp: App {
    @NSApplicationDelegateAdaptor(CleanExit.self) private var cleanExit
    @State private var model: AppModel

    init() {
        // Test calls never end up among the user's own.
        let library = CallLibrary(folder: AutomatedRun.isRequested ? nil : CallLibrary.defaultFolder)
        let session = CallSession(library: library)
        _model = State(initialValue: AppModel(session: session, library: library))
        CleanExit.willQuit = { session.save() }
        CleanExit.timeLeft = { session.backlog.timeLeft }
        // Not tied to the window: macOS may not open one when the app starts in the background.
        Task { await AutomatedRun.runIfRequested(session) }
    }

    var body: some Scene {
        Window("Baruch", id: "main") {
            MainView(model: model).frame(minWidth: 340, minHeight: 480)
        }
        .defaultSize(width: 1120, height: 760)
        .commands { WindowPlaceCommands() }
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarIcon(status: model.ongoing?.status)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MainView: View {
    @Bindable var model: AppModel
    var body: some View {
        LibraryView(calls: model.pastCalls, ongoing: model.ongoing, search: $model.search, selection: $model.selection,
                    delete: { model.deleting = model.library.call($0) }) { detail }
            .sheet(isPresented: $model.showsHebrewSetup) { HebrewSetupView(model.hebrew, actions: model.hebrewActions) }
            .alert("Delete “\(model.deleting?.title ?? "")”?", isPresented: Binding { model.deleting != nil } set: { if !$0 { model.deleting = nil } },
                   presenting: model.deleting) { call in
                Button("Delete", role: .destructive) { model.delete(call) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Its transcript and notes will be gone for good.") }
            .onChange(of: model.session.callID, initial: true) { _, id in
                guard AutomatedRun.isRequested, let id else { return }
                model.selection = id
                if let edge = AutomatedRun.side { WindowPlace.send(to: edge) }
            }
            .task {
                guard !AutomatedRun.isRequested else { return }
                await model.open()
            }
    }

    @ViewBuilder private var detail: some View {
        if let id = model.selection, id == model.ongoing?.id {
            LiveContent(model: model)
        } else if let id = model.selection, let report = model.report(id) {
            CallReportView(report, actions: model.reportActions(id)).id(id)
        } else {
            PreCallView(model.preCall, setup: $model.setup, actions: PreCallActions(
                start: { Task { await model.start() } }, refreshApps: { Task { await model.refresh() } },
                improveHebrew: { model.showsHebrewSetup = true }, fix: { model.fix($0) }))
                .task { if !AutomatedRun.isRequested { await model.refresh() } }
                .task { if !AutomatedRun.isRequested { await model.watchApps() } }
                // Coming back from System Settings or Terminal, where things get fixed.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if !AutomatedRun.isRequested { Task { await model.refresh(mayAsk: false) } }
                }
        }
    }
}

/// Its own view, so the words arriving during a call don't redraw the rest of the window.
struct LiveContent: View {
    let model: AppModel

    var body: some View {
        if let call = model.liveCall {
            LivePanelView(call, levels: { model.levels }, actions: model.liveActions)
        }
    }
}

private struct MenuBarContent: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MenuBarView(call: model.liveCall, detectedApp: model.appOnCall, recent: model.pastCalls(matching: ""), actions: .init(
            start: {
                let isOnCall = model.appOnCall != nil
                show(nil)
                if isOnCall { Task { await model.start() } }
            }, stop: { Task { await model.session.stop() } },
            openMain: { show(model.ongoing?.id ?? model.selection) }, quit: { NSApp.terminate(nil) }, open: { show($0) }))
            .task { if !AutomatedRun.isRequested { await model.watchApps() } }
    }

    private func show(_ selection: UUID?) {
        model.selection = selection
        openWindow(id: "main")
        NSApp.activate()
    }
}
