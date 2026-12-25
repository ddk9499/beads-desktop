import BeadsKit
import SwiftUI
import UniformTypeIdentifiers

/// Kanban board: Backlog · Ready · In Progress · Blocked · Done. In an editable project, dropping a card on another
/// column changes its status.
struct BoardView: View {
    @Environment(\.issueEditing) private var editing
    let board: BoardIndex
    /// Issues after filters/search; columns come from `board.columns`.
    let issues: [Issue]
    @Binding var selection: String?
    @AppStorage(SettingsKeys.doneWindowDays) private var doneWindowDays = 14
    @AppStorage(SettingsKeys.boardSort) private var sort: BoardSort = .priority
    /// The type of this board's dragged cards. Every board has its own, so nothing else can be dropped on it: not a card
    /// from another window, where the same id can be another project's issue, and nothing from other apps.
    @State private var cardType = UTType(tag: UUID().uuidString, tagClass: .filenameExtension, conformingTo: .data)
    /// Set from the start of a drag until the card is dropped or the drag is cancelled. The column under the pointer is
    /// for `DropHighlight` alone: read here, it would evaluate the whole board again for every column on the way.
    @State private var drag: CardDrag?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(visibleColumns, id: \.column) { entry in
                    IssueColumn(title: entry.column.title, symbol: Style.columnSymbol(entry.column),
                                color: Style.columnColor(entry.column), issues: entry.issues,
                                board: board, selection: $selection, dragging: dragging) {
                        if entry.column == .done { doneWindowMenu }
                    } footer: {
                        if entry.hidden > 0 {
                            Button("\(entry.hidden) older — show all") { doneWindowDays = 0 }
                                .buttonStyle(.link).font(.caption).padding(.vertical, 6)
                        }
                    }
                    .overlay {
                        if let drag, change(on: entry.column) != nil { DropHighlight(column: entry.column, drag: drag) }
                    }
                    .onDrop(of: cardType.map { [$0] } ?? [], delegate: ColumnDropDelegate(
                        accepts: { change(on: entry.column) != nil },
                        pointed: { isPointed in
                            if isPointed { drag?.column = entry.column }
                            else if drag?.column == entry.column { drag?.column = nil }
                        },
                        drop: { drop(on: entry.column) }))
                }
            }
            .padding(12)
            .dragConfiguration(DragConfiguration(operationsWithinApp: .init(allowCopy: false, allowMove: true),
                                                 operationsOutsideApp: .init(allowCopy: false)))
            // The only news of a drag that was cancelled or dropped somewhere else.
            .onDragSessionUpdated { session in
                if case .ended = session.phase { drag = nil }
            }
        }
        .toolbar {
            ToolbarItem {
                Picker("Sort", selection: $sort) {
                    ForEach(BoardSort.allCases) { Text($0.title).tag($0) }
                }
                .help("Card order within columns")
            }
        }
    }

    // MARK: Dragging

    /// `nil` in a read-only project.
    private var dragging: CardDragging? {
        guard editing.isEditable, let cardType else { return nil }
        return CardDragging(
            canDrag: { issue in
                BoardColumn.allCases.contains { EditRules.wantedStatus(dropping: issue, on: $0, in: board) != nil }
            },
            start: { issue in
                drag = CardDrag(issueID: issue.id)
                let provider = NSItemProvider()
                provider.registerDataRepresentation(for: cardType, visibility: .ownProcess) { completion in
                    completion(Data(issue.id.utf8), nil)
                    return nil
                }
                return provider
            })
    }

    /// What dropping the dragged card on the column does, or `nil` if the column doesn't accept it.
    private func change(on column: BoardColumn) -> (issue: Issue, status: String)? {
        guard editing.isEditable, let issue = drag.flatMap({ board.issuesByID[$0.issueID] }),
              let status = EditRules.wantedStatus(dropping: issue, on: column, in: board) else { return nil }
        return (issue, status)
    }

    private func drop(on column: BoardColumn) {
        guard let (issue, status) = change(on: column) else { return }
        drag = nil
        editing.perform(.status(status), issue)
    }

    private var doneWindowMenu: some View {
        Menu {
            Picker("Closed within", selection: $doneWindowDays) {
                Text("7 days").tag(7)
                Text("14 days").tag(14)
                Text("30 days").tag(30)
                Text("All").tag(0)
            }
            .pickerStyle(.inline)
        } label: {
            Text(doneWindowDays == 0 ? "All" : "\(doneWindowDays)d").font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show issues closed within…")
    }

    private struct Entry { let column: BoardColumn; let issues: [Issue]; let hidden: Int }

    private var visibleColumns: [Entry] {
        let byColumn = Dictionary(grouping: issues.filter { board.columns[$0.id] != nil }) { board.columns[$0.id]! }
        return BoardColumn.allCases.compactMap { column in
            var issues = byColumn[column] ?? []
            var hidden = 0
            if column == .done, doneWindowDays > 0 {
                let cutoff = Calendar.current.date(byAdding: .day, value: -doneWindowDays, to: .now) ?? .distantPast
                let recent = issues.filter { ($0.closedAt ?? $0.updatedAt ?? .distantPast) >= cutoff }
                hidden = issues.count - recent.count
                issues = recent
            }
            // Like Scotty: an empty Blocked column is hidden.
            if column == .blocked, issues.isEmpty { return nil }
            let sorted = column == .done
                ? issues.sorted { ($0.closedAt ?? $0.updatedAt ?? .distantPast) > ($1.closedAt ?? $1.updatedAt ?? .distantPast) }
                : sort.sorted(issues)
            return Entry(column: column, issues: sorted, hidden: hidden)
        }
    }
}

/// A card on its way to another column.
@MainActor @Observable
private final class CardDrag {
    let issueID: String
    /// The column under the pointer.
    var column: BoardColumn?

    init(issueID: String) { self.issueID = issueID }
}

/// Marks a column that accepts the dragged card, more strongly while the pointer is on it.
private struct DropHighlight: View {
    let column: BoardColumn
    let drag: CardDrag

    var body: some View {
        let isPointed = drag.column == column
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.accentColor.opacity(isPointed ? 1 : 0.45), lineWidth: isPointed ? 3 : 1.5)
            .allowsHitTesting(false)
    }
}

/// Lets the cards of a column be picked up.
struct CardDragging {
    /// `false` for a card that no column would accept.
    let canDrag: (Issue) -> Bool
    let start: (Issue) -> NSItemProvider
}

private struct ColumnDropDelegate: DropDelegate {
    let accepts: () -> Bool
    let pointed: (Bool) -> Void
    let drop: () -> Void

    func validateDrop(info: DropInfo) -> Bool { accepts() }
    func dropEntered(info: DropInfo) { pointed(true) }
    func dropExited(info: DropInfo) { pointed(false) }
    // Asked again on every move: the board may change during a drag.
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: accepts() ? .move : .forbidden) }

    func performDrop(info: DropInfo) -> Bool {
        pointed(false)
        guard accepts() else { return false }
        drop()
        return true
    }
}

/// A titled column of cards, used by the Board and Focus views.
struct IssueColumn<Accessory: View, Footer: View>: View {
    let title: String
    let symbol: String
    let color: Color
    var hint: String?
    let issues: [Issue]
    let board: BoardIndex
    @Binding var selection: String?
    /// `false` when the column sits inside an outer scroll view (grouped Focus).
    var scrolls = true
    var width: CGFloat = 290
    /// `nil` where dragging makes no sense (Focus).
    var dragging: CardDragging?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if scrolls {
                ScrollView { cards }
            } else {
                cards
            }
        }
        .frame(width: width)
        .frame(maxHeight: scrolls ? .infinity : nil, alignment: .top)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
    }

    private var cards: some View {
        LazyVStack(spacing: 8) {
            ForEach(issues) { issue in
                card(issue)
                    .onTapGesture { toggleSelection(issue.id) }
                    .accessibilityAction { toggleSelection(issue.id) }
                    .id(issue.id)
            }
            if issues.isEmpty {
                Text("No issues").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 16)
            }
            footer()
        }
        .padding(8)
    }

    private func toggleSelection(_ id: String) { selection = selection == id ? nil : id }

    @ViewBuilder private func card(_ issue: Issue) -> some View {
        let card = CardView(issue: issue, board: board, isSelected: selection == issue.id)
        // Not `draggable` with an optional item: a missing item still starts a drag, an empty one.
        if let dragging, dragging.canDrag(issue) { card.onDrag { dragging.start(issue) } } else { card }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(title).font(.headline)
            Text("\(issues.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            accessory()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .help(hint ?? "")
    }
}

extension IssueColumn where Accessory == EmptyView, Footer == EmptyView {
    init(title: String, symbol: String, color: Color, hint: String? = nil, issues: [Issue], board: BoardIndex,
         selection: Binding<String?>, scrolls: Bool = true, width: CGFloat = 290) {
        self.init(title: title, symbol: symbol, color: color, hint: hint, issues: issues, board: board,
                  selection: selection, scrolls: scrolls, width: width, accessory: { EmptyView() }, footer: { EmptyView() })
    }
}

struct CardView: View {
    let issue: Issue
    let board: BoardIndex
    let isSelected: Bool
    @Environment(\.recentChanges) private var recentChanges
    @Environment(\.issueEditing) private var editing

    private var recent: AppModel.RecentChange? {
        guard let change = recentChanges[issue.id],
              Date.now.timeIntervalSince(change.at) < AppModel.highlightDuration else { return nil }
        return change
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: Style.typeSymbol(issue.issueType))
                    .foregroundStyle(.secondary).font(.caption)
                    .help(issue.issueType)
                Text(issue.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let recent { ChangeTag(change: recent) }
                if editing.pendingIssueIDs.contains(issue.id) { PendingMark().font(.caption) }
                OriginMark(name: issue.createdBy)
                PriorityBadge(priority: issue.priority)
            }
            Text(issue.title)
                .font(.callout)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let parent = board.parent(of: issue.id) {
                Label(parent.title, systemImage: "square.stack.3d.up")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if let progress = board.progress(of: issue.id) {
                ProgressView(value: Double(progress.closed), total: Double(progress.total)) {
                    Text("\(progress.closed)/\(progress.total)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .controlSize(.small)
                // As a text: combined with the rest, a progress bar would turn the card from a button into an indicator.
                .accessibilityRepresentation { Text("\(progress.closed) of \(progress.total) closed") }
            }
            let blockers = board.blockers(of: issue)
            if !blockers.isEmpty, issue.status != "closed" {
                Label("Blocked by \(blockers.prefix(3).joined(separator: ", "))\(blockers.count > 3 ? "…" : "")",
                      systemImage: "exclamationmark.octagon")
                    .font(.caption2).foregroundStyle(.red).lineLimit(2)
            }
            let labels = board.labels[issue.id] ?? []
            if !labels.isEmpty || issue.assignee != nil {
                HStack(spacing: 4) {
                    ForEach(labels.prefix(3), id: \.self) { LabelChip(text: $0) }
                    if labels.count > 3 { Text("+\(labels.count - 3)").font(.caption2).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if let assignee = issue.assignee {
                        Label(assignee, systemImage: "person").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .padding(10)
        .background(.background, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.accentColor : recent != nil ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08),
                              lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(.rect)
        .opacity(issue.status == "closed" ? 0.75 : 1)
        // One element for VoiceOver: the context menu belongs to the whole card, not to a text in it.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .contextMenu { IssueContextMenu(issue: issue, board: board) }
        .editPrompts(issue: issue)
    }
}

#if DEBUG
/// A small board for previews.
enum SampleBoard {
    static let board = BoardIndex(BeadsData(
        commit: "sample", schemaVersion: 74,
        issues: [
            issue("bd-1", "Fix login redirect loop", "in_progress", priority: 1, type: "bug", assignee: "alice"),
            issue("bd-2", "Dark mode for the graph", "open", type: "feature"),
            issue("bd-3", "Waiting for the new API", "blocked", priority: 0),
            issue("bd-4", "Held by a tool", "hooked", priority: 3, assignee: "bot"),
            issue("bd-5", "Ship 0.1", "closed", priority: 3, type: "epic"),
        ],
        dependencies: [],
        labels: [("bd-1", "auth"), ("bd-1", "ios"), ("bd-2", "ui")].map { BeadsKit.Label(issueID: $0.0, label: $0.1) },
        customStatuses: []))

    /// bd-2 has a change on its way to the remote.
    static let editable = IssueEditing(readOnlyText: nil, pendingIssueIDs: ["bd-2"], actorName: "alice")
    static let readOnly = IssueEditing(
        readOnlyText: "Read-only: this project uses beads schema 66, the app edits schema 74.",
        readOnlyHelp: URL(string: "https://github.com/gastownhall/beads/blob/main/docs/getting-started/upgrading.md"))

    private static func issue(_ id: String, _ title: String, _ status: String, priority: Int = 2, type: String = "task",
                              assignee: String? = nil) -> Issue {
        Issue(id: id, title: title, status: status, priority: priority, issueType: type, assignee: assignee,
              createdBy: "alice", createdAt: .now, updatedAt: .now, closedAt: status == "closed" ? .now : nil)
    }
}

#Preview("Editable, bd-2 pending", traits: .fixedLayout(width: 1540, height: 420)) {
    @Previewable @State var selection: String?
    BoardView(board: SampleBoard.board, issues: SampleBoard.board.data.issues, selection: $selection)
        .environment(\.issueEditing, SampleBoard.editable)
}

#Preview("Read-only", traits: .fixedLayout(width: 1540, height: 420)) {
    @Previewable @State var selection: String?
    BoardView(board: SampleBoard.board, issues: SampleBoard.board.data.issues, selection: $selection)
        .environment(\.issueEditing, SampleBoard.readOnly)
}
#endif
