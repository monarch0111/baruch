import SwiftUI

/// A quiet label that opens the language choices.
struct LanguageMenu: View {
    let title: String
    let setting: LanguageSetting
    let detected: SpokenLanguage?
    let choose: @MainActor (LanguageSetting) -> Void

    var body: some View {
        Menu {
            Picker("Language", selection: Binding { setting } set: { choose($0) }) {
                ForEach(LanguageSetting.allCases) { option in
                    Text(option == .automatic ? automatic : option.label).tag(option)
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(QuietMenuStyle())
        .fixedSize()
    }

    private var automatic: String {
        detected.map { "Automatic (\($0.label) now)" } ?? "Automatic"
    }

    private struct QuietMenuStyle: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 12))
                .foregroundStyle(hovering ? Theme.text : Theme.muted)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(hovering ? Theme.fill : .clear, in: .capsule(style: .circular))
                .contentShape(.capsule)
                .onHover { hovering = $0 }
        }
    }
}
