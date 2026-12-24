import BeadsKit
import SwiftUI

/// Questions about edits in one window, asked one at a time. Each window has its own, so a question appears where
/// the edit was made and never in two windows at once.
@MainActor @Observable
final class EditDialogs {
    enum Question {
        case confirm(title: String, message: String, button: String)
        case name(projectName: String, choices: [String], suggestion: String)
    }

    struct Request: Identifiable {
        let id = UUID()
        let project: UUID
        let question: Question
        /// Called exactly once: with the name (or any text for a confirmation), or with `nil` if cancelled.
        fileprivate let answer: (String?) -> Void
    }

    private var requests: [Request] = []

    var current: Request? { requests.first }

    func confirm(title: String, message: String, button: String, project: UUID) async -> Bool {
        await ask(.confirm(title: title, message: message, button: button), project: project) != nil
    }

    /// The name the user chose, or `nil` if they cancelled.
    func askName(project: Project, choices: [String], suggestion: String) async -> String? {
        await ask(.name(projectName: project.displayName, choices: choices, suggestion: suggestion), project: project.id)
    }

    private func ask(_ question: Question, project: UUID) async -> String? {
        await withCheckedContinuation { continuation in
            requests.append(Request(project: project, question: question) { continuation.resume(returning: $0) })
        }
    }

    /// Does nothing if the request was already answered or cancelled.
    func answer(_ request: UUID, with answer: String?) {
        guard let index = requests.firstIndex(where: { $0.id == request }) else { return }
        requests.remove(at: index).answer(answer)
    }

    /// Cancels the questions about projects that are no longer in the list.
    func cancelAll(except projects: Set<UUID> = []) {
        for request in requests where !projects.contains(request.project) { answer(request.id, with: nil) }
    }
}

extension View {
    /// Shows this window's questions.
    func presenting(_ dialogs: EditDialogs) -> some View {
        background {
            if let request = dialogs.current {
                // A view of its own per question: SwiftUI would not open a second alert for the same view while
                // it closes the first.
                EditDialog(request: request) { dialogs.answer(request.id, with: $0) }.id(request.id)
            }
        }
    }
}

private struct EditDialog: View {
    let request: EditDialogs.Request
    let answer: (String?) -> Void
    @State private var isShown = true

    var body: some View {
        switch request.question {
        case let .confirm(title, message, button):
            Color.clear.alert(title, isPresented: $isShown) {
                Button(button, role: .destructive) { answer(button) }
                Button("Cancel", role: .cancel) { answer(nil) }
            } message: {
                Text(message)
            }
        case let .name(projectName, choices, suggestion):
            // However the sheet closes, the question gets an answer: an open one would hold back all later ones. After
            // a button this does nothing.
            Color.clear.sheet(isPresented: $isShown, onDismiss: { answer(nil) }) {
                NameDialog(projectName: projectName, choices: choices, name: suggestion, answer: answer)
            }
        }
    }
}

/// Asks for the user's name in beads. The text field holds the answer; picking a name fills it in.
private struct NameDialog: View {
    let projectName: String
    let choices: [String]
    @State var name: String
    let answer: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Which name do you use here?").font(.headline)
                Text(projectName).font(.callout).foregroundStyle(.secondary)
            }
            if !choices.isEmpty {
                List(choices, id: \.self, selection: choice) { Text($0).lineLimit(1) }
                    .listStyle(.bordered)
                    .frame(height: 130)
                    .accessibilityLabel("Names in this project")
            }
            TextField("Name", text: $name, prompt: Text("Name"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            Text("The name is stored with your changes and is visible to everyone who can read this repository.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { answer(nil) }.keyboardShortcut(.cancelAction)
                // Reads the name when it runs: for the Return key SwiftUI may keep the action of an earlier `body`,
                // and a value captured there would be the name from before the user picked another.
                Button("Use This Name") { if let valid { answer(valid) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(valid == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var valid: String? { ActorName.normalized(name) }

    private var choice: Binding<String?> {
        Binding(get: { choices.contains(name) ? name : nil }, set: { if let picked = $0 { name = picked } })
    }
}
