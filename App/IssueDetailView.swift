import BeadsKit
import SwiftUI

/// Inspector for one bead: fields (menus if the project is editable), hierarchy, dependencies (clickable), long text,
/// comments.
struct IssueDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.issueEditing) private var editing
    let projectID: UUID
    let issue: Issue
    let board: BoardIndex
    @Binding var selection: String?
    var showInGraph: ((String) -> Void)?

    @State private var detail: IssueDetail?
    @State private var loadError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                readOnlyNote
                fields
                hierarchy
                dependencies
                texts
                comments
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Reload when the issue or the snapshot changes (a sync may have updated it).
        .task(id: "\(issue.id)@\(board.data.commit)") { await load() }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: Style.typeSymbol(issue.issueType)).foregroundStyle(.secondary)
                Text(issue.id).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Button { issue.copyID() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy ID")
                Spacer()
                if editing.pendingIssueIDs.contains(issue.id) { PendingMark() }
                priority
                Button { selection = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close details (Esc)")
            }
            Text(issue.title).font(.title3.weight(.semibold)).textSelection(.enabled)
            HStack {
                if let column = board.columns[issue.id] {
                    Label(column.title, systemImage: Style.columnSymbol(column))
                        .font(.caption).foregroundStyle(Style.columnColor(column))
                }
                Spacer()
                if let showInGraph {
                    Button { showInGraph(issue.id) } label: {
                        Label("Show in Graph", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .buttonStyle(.link).font(.caption)
                    .help(issue.issueType == "epic" ? "Show this epic's graph" : "Show blockers and dependents")
                }
            }
        }
    }

    @ViewBuilder private var priority: some View {
        if editing.canEdit(.priority, of: issue) {
            FieldMenu(field: .priority, spokenValue: "P\(issue.priority)") {
                PriorityMenuItems(issue: issue, board: board)
            } value: {
                PriorityBadge(priority: issue.priority)
            }
            .padding(.trailing, 5) // Its highlight must not touch the close button.
        } else {
            PriorityBadge(priority: issue.priority)
        }
    }

    /// Why the project can't be edited. An empty reason (still finding out) shows nothing.
    @ViewBuilder private var readOnlyNote: some View {
        if let text = editing.readOnlyText, !text.isEmpty {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text).textSelection(.enabled)
                    // Not a link inside the text: SwiftUI shows those to VoiceOver as disabled.
                    if let help = editing.readOnlyHelp {
                        Link("How to upgrade a project…", destination: help).foregroundStyle(.link)
                    }
                }
            } icon: {
                Image(systemName: "lock")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            row(.status, issue.status) { StatusMenuItems(issue: issue, board: board) }
            row(.type, issue.issueType) { TypeMenuItems(issue: issue, board: board) }
            if let assignee = issue.assignee ?? (editing.isEditable ? "Nobody" : nil) {
                row(.assignee, assignee) { AssigneeMenuItems(issue: issue, board: board) }
            }
            if let owner = issue.owner { row("Owner", owner) }
            GridRow {
                Text("Created by").foregroundStyle(.secondary)
                HStack(spacing: 4) { OriginMark(name: issue.createdBy); Text(issue.createdBy ?? "unknown") }
            }
            if let d = issue.createdAt { row("Created", d.relative, help: d.formatted()) }
            if let d = issue.updatedAt { row("Updated", d.relative, help: d.formatted()) }
            if let d = issue.closedAt { row("Closed", d.relative, help: d.formatted()) }
            if editing.isEditable || board.labels[issue.id]?.isEmpty == false {
                GridRow {
                    Text(EditField.labels.title).foregroundStyle(.secondary)
                    LabelsEditor(issue: issue, board: board)
                }
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var hierarchy: some View {
        if let parent = board.parent(of: issue.id) {
            section("Epic") { IssueLink(issue: parent, selection: $selection) }
        }
        let children = board.children(of: issue.id)
        if !children.isEmpty, let progress = board.progress(of: issue.id) {
            section("Children · \(progress.closed)/\(progress.total) closed") {
                ProgressView(value: Double(progress.closed), total: Double(progress.total)).controlSize(.small)
                ForEach(BoardSort.priority.sorted(children)) { IssueLink(issue: $0, selection: $selection) }
            }
        }
    }

    @ViewBuilder private var dependencies: some View {
        let blockers = board.blockers(of: issue)
        if !blockers.isEmpty {
            section("Blocked by") {
                ForEach(blockers, id: \.self) { id in
                    if let target = board.issuesByID[id] {
                        IssueLink(issue: target, selection: $selection)
                    } else {
                        Text(id).font(.callout.monospaced()).foregroundStyle(.secondary).help("Not in this repository")
                    }
                }
            }
        }
        let blocking = board.blocking(issue.id).filter { $0.status != "closed" }
        if !blocking.isEmpty {
            section("Blocks") { ForEach(blocking) { IssueLink(issue: $0, selection: $selection) } }
        }
        let links = board.otherLinks(of: issue.id)
        if !links.isEmpty {
            section("Related") {
                ForEach(links, id: \.issue.id) { link in
                    HStack(spacing: 6) {
                        Text(link.type).font(.caption).foregroundStyle(.secondary).frame(minWidth: 90, alignment: .leading)
                        IssueLink(issue: link.issue, selection: $selection)
                    }
                }
            }
        }
    }

    @ViewBuilder private var texts: some View {
        if let detail {
            textSection("Description", detail.description)
            textSection("Design", detail.design)
            textSection("Acceptance criteria", detail.acceptanceCriteria)
            textSection("Notes", detail.notes)
        } else if let loadError {
            Label(loadError, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder private var comments: some View {
        if let detail, !detail.comments.isEmpty {
            section("Comments · \(detail.comments.count)") {
                ForEach(detail.comments) { comment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            OriginMark(name: comment.author)
                            Text(comment.author ?? "unknown").font(.caption.weight(.semibold))
                            if let d = comment.createdAt {
                                Text(d.relative).font(.caption).foregroundStyle(.secondary).help(d.formatted())
                            }
                        }
                        MarkdownText(source: comment.text).font(.callout)
                    }
                    .padding(8)
                    .background(.background.secondary, in: .rect(cornerRadius: 6))
                }
            }
        }
    }

    // MARK: Helpers

    private func row(_ title: String, _ value: String, help: String? = nil) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).help(help ?? "")
        }
    }

    /// A row whose value is a menu if the user can change it, and plain text otherwise.
    private func row<Items: View>(_ field: EditField, _ value: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        GridRow {
            Text(field.title).foregroundStyle(.secondary)
            if editing.canEdit(field, of: issue) {
                FieldMenu(field: field, spokenValue: value, items: items) { Text(value).lineLimit(1) }
                    .editPrompts(issue: issue)
            } else {
                Text(value).textSelection(.enabled)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }

    @ViewBuilder private func textSection(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            section(title) { MarkdownText(source: text).font(.callout) }
        }
    }

    private func load() async {
        loadError = nil
        do {
            detail = try await model.detail(issue.id, project: projectID)
        } catch {
            detail = nil
            loadError = "Couldn't load details: \(error)"
        }
    }
}

/// A clickable reference to another bead in the same project.
struct IssueLink: View {
    let issue: Issue
    @Binding var selection: String?

    var body: some View {
        Button { selection = issue.id } label: {
            HStack(spacing: 6) {
                Image(systemName: issue.status == "closed" ? "checkmark.circle.fill" : Style.typeSymbol(issue.issueType))
                    .foregroundStyle(issue.status == "closed" ? Color.green : Color.secondary)
                Text(issue.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                Text(issue.title).lineLimit(1).strikethrough(issue.status == "closed", color: .secondary)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .font(.callout)
        .help(issue.title)
    }
}

/// Wrapping row layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, point) in arrange(width: bounds.width, subviews: subviews).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowHeight), points)
    }
}

#if DEBUG
/// The inspector without the texts and comments: those come from the project's files.
private struct DetailPreview: View {
    let id: String
    let editing: IssueEditing

    var body: some View {
        if let issue = SampleBoard.board.issuesByID[id] {
            IssueDetailView(projectID: UUID(), issue: issue, board: SampleBoard.board, selection: .constant(id))
                .environment(AppModel(services: .live))
                .environment(\.issueEditing, editing)
                .frame(width: 400, height: 420)
        }
    }
}

#Preview("Editable") { DetailPreview(id: "bd-1", editing: SampleBoard.editable) }
#Preview("Pending, nobody assigned") { DetailPreview(id: "bd-2", editing: SampleBoard.editable) }
#Preview("Status set by a tool") { DetailPreview(id: "bd-4", editing: SampleBoard.editable) }
#Preview("Read-only") { DetailPreview(id: "bd-1", editing: SampleBoard.readOnly) }
#endif
