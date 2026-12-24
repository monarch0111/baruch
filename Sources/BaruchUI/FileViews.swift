import SwiftUI
import UniformTypeIdentifiers

/// Adding and removing files for a call.
public struct FileActions {
    var add: @MainActor ([URL]) -> Void
    var remove: @MainActor (AttachedFile.ID) -> Void
    public init(add: @escaping @MainActor ([URL]) -> Void, remove: @escaping @MainActor (AttachedFile.ID) -> Void) { (self.add, self.remove) = (add, remove) }
}

/// One file with what is wrong with it, if anything, and a way to take it off again.
struct FileRow: View {
    let file: AttachedFile
    let remove: @MainActor (AttachedFile.ID) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.frame(width: 14).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.name).font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).help(file.name)
                switch file.state {
                case .reading: Text("Reading it…").font(.system(size: 11)).foregroundStyle(Theme.muted)
                case .ready(let note):
                    if let note { Text(note).font(.system(size: 11)).foregroundStyle(Theme.amberText).fixedSize(horizontal: false, vertical: true) }
                case .failed(let why): Text(why).font(.system(size: 11)).foregroundStyle(Theme.redText).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button("Remove \(file.name)", systemImage: "xmark") { remove(file.id) }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                .frame(width: 20, height: 20).contentShape(.rect)
                .help("Remove this file")
        }
    }

    @ViewBuilder private var icon: some View {
        switch file.state {
        case .reading: ProgressView().controlSize(.mini)
        case .ready: Image(systemName: "doc.text").font(.system(size: 12)).foregroundStyle(Theme.brandText)
        case .failed: Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Theme.redText)
        }
    }
}

/// What can be picked. Anything can be dropped, and what can't be read says so.
private let types: [UTType] = [.pdf, .rtf, UTType("org.openxmlformats.wordprocessingml.document"), .plainText, .commaSeparatedText, .json].compactMap { $0 }

/// Files can be dropped anywhere on the view, or picked while `isPicking`.
struct TakesFiles: ViewModifier {
    let actions: FileActions?
    @Binding var isPicking: Bool
    @State private var isOver = false

    func body(content: Content) -> some View {
        if let actions {
            content
                .dropDestination(for: URL.self) { urls, _ in
                    let files = urls.filter(\.isFileURL)
                    if !files.isEmpty { actions.add(files) }
                    return !files.isEmpty
                } isTargeted: { isOver = $0 }
                .overlay {
                    if isOver {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).padding(4).allowsHitTesting(false)
                    }
                }
                .fileImporter(isPresented: $isPicking, allowedContentTypes: types, allowsMultipleSelection: true) {
                    if case .success(let urls) = $0 { actions.add(urls) }
                }
        } else { content }
    }
}
