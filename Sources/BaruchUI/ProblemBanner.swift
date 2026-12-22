import SwiftUI

/// Says what is wrong, what still works, and how to fix it.
public struct ProblemBanner: View {
    @AppStorage("provider") private var storedProvider = ""
    @AppStorage("useCodex") private var useCodex = false
    private var provider: AssistantProvider {
        AssistantProvider(rawValue: storedProvider) ?? (useCodex ? .codex : .claude)
    }
    let problem: Problem
    var compact = false
    /// After the call there is nothing left to transcribe.
    var callEnded = false
    let onFix: @MainActor (Problem) -> Void

    /// `onFix` should open the right System Settings page for permissions, and check again for everything else.
    public init(_ problem: Problem, compact: Bool = false, onFix: @escaping @MainActor (Problem) -> Void) {
        (self.problem, self.compact, self.onFix) = (problem, compact, onFix)
    }

    init(afterCall problem: Problem, onFix: @escaping @MainActor (Problem) -> Void) {
        self.init(problem, onFix: onFix)
        callEnded = true
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(foreground)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: compact ? 2 : 6) {
                Text(title).font(.system(size: compact ? 12 : 13, weight: .semibold)).foregroundStyle(foreground)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.body)
                    .fixedSize(horizontal: false, vertical: true)
                if let command, !compact { CommandRow(command: command).padding(.top, 2) }
                if let fix, !compact { Button(fix) { onFix(problem) }.buttonStyle(PillButtonStyle()).padding(.top, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let fix, compact { Button(fix) { onFix(problem) }.buttonStyle(PillButtonStyle()) }
        }
        .padding(compact ? 10 : 14)
        .background(isWarning ? Theme.amberTint : Theme.redTint, in: shape)
        .overlay(shape.strokeBorder(isWarning ? Theme.amberBorder : Theme.redBorder))
        .accessibilityElement(children: .contain)
    }

    private var shape: RoundedRectangle { .init(cornerRadius: compact ? Theme.innerRadius : Theme.cardRadius, style: .continuous) }
    private var foreground: Color { isWarning ? Theme.amberText : Theme.redText }
    private var isWarning: Bool {
        switch problem {
        case .usageLimit, .noSound: true
        default: false
        }
    }
    private var icon: String {
        switch problem {
        case .usageLimit: "clock.badge.exclamationmark"
        case .noSound: "speaker.slash.fill"
        default: "exclamationmark.triangle.fill"
        }
    }

    private var title: String {
        switch problem {
        case .microphonePermission: "Baruch can't use the microphone"
        case .screenRecordingPermission: "Baruch can't hear the meeting"
        case .claudeNotInstalled: "\(provider.label) isn't installed"
        case .claudeNotLoggedIn: "\(provider.label) isn't logged in"
        case .usageLimit: "Assistant usage limit reached"
        case .noSound(let app): "No sound from \(app) yet"
        case .other: "Something went wrong"
        }
    }

    private var message: String {
        switch problem {
        case .microphonePermission:
            return "Without it, your side of the call is missing. Turn on Baruch under Microphone in System Settings."
        case .screenRecordingPermission:
            return "Meeting sound comes through Screen & System Audio Recording. Turn on Baruch there, then reopen the app."
        case .claudeNotInstalled where provider == .codex:
            return "Install Codex CLI, then run “codex login” in Terminal to enable notes and answers."
        case .claudeNotLoggedIn where provider == .codex:
            return "Run “codex login” in Terminal to enable notes and answers."
        case .claudeNotInstalled where provider == .agy:
            return "Install Antigravity CLI, then run “agy login” in Terminal to enable notes and answers."
        case .claudeNotLoggedIn where provider == .agy:
            return "Run “agy login” in Terminal to enable notes and answers."
        case .claudeNotInstalled where callEnded: return "To write the notes, install Claude Code by pasting this in Terminal:"
        case .claudeNotLoggedIn where callEnded: return "To write the notes, paste this in Terminal and log in:"
        case .claudeNotInstalled:
            return compact ? "Still transcribing. Notes and answers need Claude Code."
                : "You can still get a transcript. Notes and answers need Claude Code; paste this in Terminal:"
        case .claudeNotLoggedIn:
            return compact ? "Still transcribing. For notes, run “claude auth login” in Terminal."
                : "You can still get a transcript. For notes and answers, paste this in Terminal and log in:"
        case .usageLimit(let resets):
            let when = resets.map { "after \($0.formatted(date: .omitted, time: .shortened))" } ?? "when it resets"
            return callEnded ? "The notes can be written \(when)." : "Still transcribing. Notes catch up \(when)."
        case .noSound: return "If someone is talking, check that the call or its browser tab isn't muted."
        case .other(let text): return text
        }
    }

    private var command: String? {
        switch problem {
        case .claudeNotInstalled:
            switch provider {
            case .claude: "curl -fsSL https://claude.ai/install.sh | bash"
            case .codex: "brew install --cask codex"
            case .agy: "curl -fsSL https://antigravity.google/cli/install.sh | bash"
            }
        case .claudeNotLoggedIn:
            switch provider {
            case .claude: "claude auth login"
            case .codex: "codex login"
            case .agy: "agy login"
            }
        default: nil
        }
    }

    private var fix: String? {
        switch problem {
        case .microphonePermission, .screenRecordingPermission: "Open Settings"
        case .claudeNotInstalled, .claudeNotLoggedIn: "Check again"
        case .usageLimit, .noSound, .other: nil
        }
    }
}
