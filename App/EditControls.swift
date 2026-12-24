import AppKit
import BeadsKit
import SwiftUI

// MARK: - Menu contents, shared by the inspector and the card's context menu

struct PriorityMenuItems: View {
    @Environment(\.issueEditing) private var editing
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        ForEach([0, 1, 2, 3, 4], id: \.self) { priority in
            ChoiceItem(title: "P\(priority)", isCurrent: issue.priority == priority) {
                editing.perform(.priority(priority), issue)
            }
        }
    }
}

struct StatusMenuItems: View {
    @Environment(\.issueEditing) private var editing
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        ForEach(EditRules.statusOptions(board), id: \.self) { status in
            ChoiceItem(title: status, isCurrent: issue.status == status) { editing.perform(.status(status), issue) }
        }
    }
}

struct TypeMenuItems: View {
    @Environment(\.issueEditing) private var editing
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        ForEach(EditRules.typeOptions(board), id: \.self) { type in
            ChoiceItem(title: type, isCurrent: issue.issueType == type) { editing.perform(.type(type), issue) }
        }
    }
}

struct AssigneeMenuItems: View {
    @Environment(\.issueEditing) private var editing
    @Environment(\.editPrompt) private var prompt
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        if let me = editing.actorName { choice("Me", me) }
        choice("Nobody", nil)
        if !otherNames.isEmpty {
            Divider()
            ForEach(otherNames, id: \.self) { choice($0, $0) }
        }
        Divider()
        Button("Other…") { prompt.wrappedValue = .assignee }
    }

    /// Names in use, without the user's own ("Me") and the entry for unassigned issues ("Nobody").
    private var otherNames: [String] {
        board.assigneeOptions.filter { $0 != IssueFilter.unassigned && $0 != editing.actorName }
    }

    private func choice(_ title: String, _ name: String?) -> some View {
        ChoiceItem(title: title, isCurrent: issue.assignee == name) { editing.perform(.assignee(name), issue) }
    }
}

struct LabelMenuItems: View {
    @Environment(\.issueEditing) private var editing
    @Environment(\.editPrompt) private var prompt
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        let current = Set(board.labels[issue.id] ?? [])
        ForEach(board.labelOptions, id: \.self) { label in
            Toggle(label, isOn: Binding(
                get: { current.contains(label) },
                set: { editing.perform($0 ? .addLabel(label) : .removeLabel(label), issue) }))
        }
        if !board.labelOptions.isEmpty { Divider() }
        Button("New label…") { prompt.wrappedValue = .label }
    }
}

/// A menu item with a checkmark on the current value. Choosing that one again does nothing.
private struct ChoiceItem: View {
    let title: String
    let isCurrent: Bool
    let choose: () -> Void

    var body: some View {
        Toggle(title, isOn: Binding(get: { isCurrent }, set: { if $0 { choose() } }))
    }
}

/// Context menu of a card. It offers everything that dragging does, for people who can't use a pointer.
struct IssueContextMenu: View {
    @Environment(\.issueEditing) private var editing
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        if editing.isEditable {
            submenu(.priority) { PriorityMenuItems(issue: issue, board: board) }
            submenu(.status) { StatusMenuItems(issue: issue, board: board) }
            submenu(.type) { TypeMenuItems(issue: issue, board: board) }
            submenu(.assignee) { AssigneeMenuItems(issue: issue, board: board) }
            submenu(.labels) { LabelMenuItems(issue: issue, board: board) }
            Divider()
        }
        Button("Copy ID") { issue.copyID() }
    }

    private func submenu<Items: View>(_ field: EditField, @ViewBuilder items: () -> Items) -> some View {
        Menu(field.title, content: items).disabled(!editing.canEdit(field, of: issue))
    }
}

extension EditField {
    var title: String {
        switch self {
        case .priority: "Priority"
        case .type: "Type"
        case .status: "Status"
        case .assignee: "Assignee"
        case .labels: "Labels"
        }
    }
}

extension IssueEditing {
    /// The project is editable, and so is this field of this issue.
    func canEdit(_ field: EditField, of issue: Issue) -> Bool {
        isEditable && EditRules.canEdit(field, of: issue)
    }
}

extension Issue {
    @MainActor func copyID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
    }
}

// MARK: - Inspector controls

/// A field's value in the inspector. Looks like plain text until the pointer or the keyboard focus is on it, then
/// shows that it is a menu.
struct FieldMenu<Value: View, Items: View>: View {
    let field: EditField
    /// The value in words, for VoiceOver.
    let spokenValue: String
    @ViewBuilder let items: () -> Items
    @ViewBuilder let value: () -> Value

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 3) {
                value()
                // Always laid out, so nothing moves when it appears.
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary).opacity(isActive ? 1 : 0)
            }
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.quaternary.opacity(isActive ? 1 : 0), in: .rect(cornerRadius: 5))
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .focused($isFocused)
        .onHover { isHovered = $0 }
        // Keeps the text in line with the rows that are not controls.
        .padding(.horizontal, -5).padding(.vertical, -1)
        .accessibilityLabel("\(field.title), \(spokenValue)")
    }

    private var isActive: Bool { isHovered || isFocused }
}

/// Labels of an issue as chips; in an editable project with × on each, and "+" to add one.
struct LabelsEditor: View {
    @Environment(\.issueEditing) private var editing
    let issue: Issue
    let board: BoardIndex

    var body: some View {
        let canEdit = editing.canEdit(.labels, of: issue)
        FlowLayout(spacing: 4) {
            ForEach(board.labels[issue.id] ?? [], id: \.self) { label in
                if canEdit { removableChip(label) } else { LabelChip(text: label) }
            }
            if canEdit { addMenu }
        }
    }

    private func removableChip(_ label: String) -> some View {
        HStack(spacing: 3) {
            Text(label).lineLimit(1)
            Button { editing.perform(.removeLabel(label), issue) } label: {
                Image(systemName: "xmark").imageScale(.small).foregroundStyle(.secondary).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Remove label")
            .accessibilityLabel("Remove label \(label)")
        }
        .font(.caption2)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(.quaternary, in: .capsule)
    }

    private var addMenu: some View {
        Menu { LabelMenuItems(issue: issue, board: board) } label: {
            Image(systemName: "plus")
                .font(.caption2)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.quaternary, in: .capsule)
                .contentShape(.capsule)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Add or remove labels")
        .accessibilityLabel("Labels, add or remove")
        .editPrompts(issue: issue)
    }
}

/// Marks an issue with changes that are not on the remote yet.
struct PendingMark: View {
    var body: some View {
        Image(systemName: "arrow.up.circle")
            .foregroundStyle(.secondary)
            .help("Sending…")
            .accessibilityLabel("Sending…")
    }
}

// MARK: - Typing a value

/// A value that is typed instead of chosen from a menu.
enum EditPrompt: Identifiable {
    case assignee, label

    var id: Self { self }

    var placeholder: String { self == .assignee ? "Name" : "Label" }
    var verb: String { self == .assignee ? "Assign" : "Add" }
    /// Always shown under the field, and in red while the typed value breaks it.
    var rule: String {
        switch self {
        case .assignee: "A name of up to 100 characters, as it is used in beads."
        case .label: "A label can't be empty or contain a comma."
        }
    }

    func title(_ issue: Issue) -> String {
        switch self {
        case .assignee: "Assign \(issue.id) to"
        case .label: "New label for \(issue.id)"
        }
    }

    /// `nil` if the text is not a valid value.
    func action(_ text: String) -> EditAction? {
        switch self {
        case .assignee: ActorName.normalized(text).map { .assignee($0) }
        case .label: EditRules.normalizedLabel(text).map { .addLabel($0) }
        }
    }
}

extension EnvironmentValues {
    /// Set by a menu item to ask for a value. The menu is gone by then, so the view it belongs to shows the field:
    /// see `editPrompts(issue:)`.
    @Entry var editPrompt: Binding<EditPrompt?> = .constant(nil)
}

extension View {
    /// Shows the text field that "Other…" and "New label…" in this view's menus ask for.
    func editPrompts(issue: Issue) -> some View { modifier(EditPrompts(issue: issue)) }
}

private struct EditPrompts: ViewModifier {
    let issue: Issue
    @State private var prompt: EditPrompt?

    func body(content: Content) -> some View {
        content
            .environment(\.editPrompt, $prompt)
            .popover(item: $prompt) { EditPromptField(prompt: $0, issue: issue) }
            // The inspector shows another issue now: the text was not meant for it.
            .onChange(of: issue.id) { prompt = nil }
    }
}

private struct EditPromptField: View {
    @Environment(\.issueEditing) private var editing
    @Environment(\.dismiss) private var dismiss
    let prompt: EditPrompt
    let issue: Issue
    @State private var text = ""

    var body: some View {
        let action = prompt.action(text)
        VStack(alignment: .leading, spacing: 8) {
            Text(prompt.title(issue)).font(.headline)
            HStack {
                TextField(prompt.placeholder, text: $text)
                Button(prompt.verb) {
                    guard let action else { return }
                    dismiss()
                    editing.perform(action, issue)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(action == nil)
            }
            Text(prompt.rule)
                .font(.caption)
                .foregroundStyle(action == nil && !text.isEmpty ? Color.red : Color.secondary)
        }
        .padding(12)
        .frame(width: 300)
    }
}
