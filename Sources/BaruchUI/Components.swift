import SwiftUI

// MARK: Buttons

struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    var kind = Kind.secondary
    var large = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 14 : 12, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, large ? 20 : 12)
            .frame(minHeight: large ? 38 : 28)
            .background(background(pressed: configuration.isPressed), in: .capsule(style: .circular))
            .overlay { if kind == .secondary { Capsule(style: .circular).strokeBorder(Theme.border) } }
            .contentShape(.capsule)
            .contentShape(.focusEffect, .capsule)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .primary: .white
        case .secondary: Theme.text
        case .quiet: Theme.brandText
        }
    }

    private func background(pressed: Bool) -> Color {
        let active = enabled && (hovering || pressed)
        return switch kind {
        case .primary: active ? Theme.brandPressed : Theme.brand
        case .secondary: active ? Theme.fill : Theme.card
        case .quiet: active ? Theme.brandTint : .clear
        }
    }
}

struct IconButtonStyle: ButtonStyle {
    var tint = Theme.muted
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hovering && enabled ? Theme.text : tint)
            .frame(width: 28, height: 28)
            .background(enabled && (hovering || configuration.isPressed) ? Theme.fill : .clear, in: .circle)
            .contentShape(.circle)
            .contentShape(.focusEffect, .circle)
            .opacity(enabled ? 1 : 0.35)
            .onHover { hovering = $0 }
    }
}

/// Copies through the caller's action and says so for a moment.
struct CopyButton: View {
    var title: LocalizedStringKey = "Copy"
    let action: @MainActor () -> Void
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc") {
            action()
            copied = true
            copies += 1
        }
        .task(id: copies) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = false }
        }
    }
}

/// Meridian's pill navigation. VoiceOver sees an ordinary picker.
struct PillTabs<Value: Hashable>: View {
    let title: LocalizedStringKey
    let options: [(label: String, value: Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button(option.label) { selection = option.value }
                    .buttonStyle(TabStyle(selected: selection == option.value))
            }
        }
        .padding(3)
        .background(Theme.fill, in: .capsule)
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
            }
            .pickerStyle(.segmented)
        }
    }

    private struct TabStyle: ButtonStyle {
        let selected: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Theme.text : Theme.muted)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background { if selected { Capsule().fill(Theme.raised).shadow(color: .black.opacity(0.12), radius: 1, y: 0.5) } }
                .contentShape(.capsule)
                .contentShape(.focusEffect, .capsule)
        }
    }
}

/// Keeps its colour while another app is in front, as in most calls; the system's switch turns grey then.
struct PillSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label.font(.system(size: 12)).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                Capsule().fill(on ? Theme.brand : Theme.fill)
                    .strokeBorder(on ? .clear : Theme.muted)
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(on ? .white : Theme.muted).padding(3) }
                    .frame(width: 28, height: 16)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

struct PillProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geo in
            Capsule().fill(Theme.fill)
            Capsule().fill(Theme.accent).frame(width: max(6, geo.size.width * (configuration.fractionCompleted ?? 0)))
        }
        .frame(height: 6)
    }
}

// MARK: Small pieces

struct SectionLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Chip: View {
    enum Tone { case neutral, brand, amber, green }
    let text: String
    var icon: String?
    var tone = Tone.neutral

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(background, in: .capsule)
    }

    private var foreground: Color {
        switch tone {
        case .neutral: Theme.muted
        case .brand: Theme.brandText
        case .amber: Theme.amberText
        case .green: Theme.greenText
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: Theme.fill
        case .brand: Theme.brandTint
        case .amber: Theme.amberTint
        case .green: Theme.greenTint
        }
    }
}

/// A command to paste in Terminal, left to right in every language.
struct CommandRow: View {
    let command: String

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyButton {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .buttonStyle(IconButtonStyle())
            .help("Copy command")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(Theme.fill, in: .rect(cornerRadius: 10, style: .continuous))
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct BulletList: View {
    let items: [String]
    var icon = "checkmark"
    var size: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: size - 3, weight: .semibold))
                        .foregroundStyle(Theme.brandText)
                        .accessibilityHidden(true)
                    Text(item)
                        .font(.system(size: size))
                        .foregroundStyle(Theme.body)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .directed(by: item)
            }
        }
        .environment(\.blockLanguage, CallTextDirection.language(of: items))
    }
}

/// A summary: lines starting with "- " are points, anything else is a paragraph. Older calls have only a paragraph.
struct SummaryText: View {
    let text: String
    var spacing: CGFloat = 7

    var body: some View {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let isPoint = line.hasPrefix("- ")
                let words = isPoint ? String(line.dropFirst(2)) : line
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if isPoint { Text(verbatim: "•").foregroundStyle(Theme.brandText).accessibilityHidden(true) }
                    Text(words).foregroundStyle(Theme.text).lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.bottom, !isPoint && index < lines.count - 1 ? 3 : 0)
                .directed(by: words)
            }
        }
        .font(.system(size: 13))
        .environment(\.blockLanguage, CallTextDirection.language(of: lines))
    }
}

struct TranscriptList: View {
    let lines: [TranscriptLine]
    var size: CGFloat = 13

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                // Consecutive lines from one side read as a paragraph group under a single name.
                // Without names there is only the time to tell them apart.
                let first = index == 0 || lines[index - 1].label != line.label || line.label.isEmpty && lines[index - 1].time != line.time
                VStack(alignment: .leading, spacing: 3) {
                    if first {
                        HStack(spacing: 6) {
                            if !line.label.isEmpty {
                                Text(line.label)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(line.side == .me ? Theme.brandText : Theme.text)
                            }
                            Text(line.time, format: .dateTime.hour().minute())
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    Text(line.text)
                        .font(.system(size: size))
                        .foregroundStyle(line.isFinal ? Theme.body : Theme.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .directed(by: line.text)
                .environment(\.blockLanguage, line.language)
                .padding(.top, index == 0 ? 0 : first ? 14 : 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: line.label.isEmpty ? line.text : "\(line.label): \(line.text)"))
            }
        }
    }
}

extension Side {
    var label: String { self == .me ? String(localized: "Me") : String(localized: "Them") }
}

func clockText(_ seconds: TimeInterval) -> String {
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

/// When, how long and where, as far as it is known.
func callFacts(_ date: String, _ duration: TimeInterval?, _ appName: String) -> String {
    [date, duration.map(durationText), appName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
}

func durationText(_ seconds: TimeInterval) -> String {
    let minutes = max(1, Int((seconds / 60).rounded()))
    let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
    if hours == 0 { return String(localized: "\(minutes) min") }
    return rest == 0 ? String(localized: "\(hours) hr") : String(localized: "\(hours) hr \(rest) min")
}
