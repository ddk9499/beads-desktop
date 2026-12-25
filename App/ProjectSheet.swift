import BeadsKit
import SwiftUI

/// Adds a repository (address → key → check of account and beads data → add) or changes the key of one in the list.
struct ProjectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The project whose key changes; `nil` = add one.
    private let project: Project?
    private let onDone: (UUID) -> Void

    @State private var address: String
    @State private var keyPath: String?
    @State private var check: AppModel.AccessCheck?
    @State private var checking = false
    @State private var error: String?
    @State private var keys: [URL] = []

    /// - Parameter onDone: gets the project that was added, or found in the list.
    init(changingKeyOf project: Project? = nil, onDone: @escaping (UUID) -> Void = { _ in }) {
        self.project = project
        self.onDone = onDone
        _address = State(initialValue: project?.remote.gitURL ?? "")
        _keyPath = State(initialValue: project?.identity.privateKeyPath)
    }

    private var parsed: Result<RemoteURL, RemoteURL.ParseError>? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do { return .success(try RemoteURL.parse(trimmed)) } catch { return .failure(error) }
    }

    /// Whether the repository is in the list with another key than the picked one.
    private var changesKey: Bool {
        // As it is now: another window may have changed the key since this sheet was opened.
        let existing = model.projects.first { $0.id == project?.id || $0.remote == parsedRemote }
        return existing.map { $0.identity.privateKeyPath != keyPath } ?? false
    }

    /// The project's key is offered even if it is no longer among the user's.
    private var keyPaths: [String] {
        let paths = keys.map(\.path)
        guard let current = project?.identity.privateKeyPath, !paths.contains(current) else { return paths }
        return paths + [current]
    }

    private var hasData: Bool {
        if case .success(.some) = check?.data { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    if let project {
                        LabeledContent("Repository") { Text(project.remote.gitURL).textSelection(.enabled) }
                    } else {
                        addressField
                    }
                }
                Section {
                    Picker("SSH key", selection: $keyPath) {
                        Text("Default (~/.ssh/config, agent)").tag(String?.none)
                        ForEach(keyPaths, id: \.self) { Text(($0 as NSString).lastPathComponent).tag(Optional($0)) }
                    }
                } footer: {
                    Text("With several GitHub accounts on this Mac, pick the key of the account that can see the repository. "
                        + "Editing issues needs write access.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Access") {
                    if checking {
                        HStack { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
                    } else if let check {
                        CheckRow(result: check.account.map { "Signs in as \($0)" })
                        CheckRow(result: check.data.flatMap { sha in
                            sha.map { .success("beads data found (\($0.prefix(8)))") } ?? .failure(RemoteError.noBeadsData)
                        })
                    } else {
                        Button("Check access") { Task { await runCheck() } }
                            .disabled(parsedRemote == nil)
                    }
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520)
        .task { keys = SSHProbe.availableKeys() }
        .onChange(of: address) { check = nil }
        .onChange(of: keyPath) { check = nil }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(changesKey || project != nil ? "Change Key" : "Add") { finish() }
                    .disabled(parsedRemote == nil || checking || (check != nil && !hasData) || (project != nil && !changesKey))
                    .help(check == nil ? "Doesn't check the access; you can do that first" : "")
            }
        }
    }

    @ViewBuilder private var addressField: some View {
        TextField("Repository", text: $address, prompt: Text("git@github.com:owner/repo.git"))
            .onSubmit { Task { await runCheck() } }
        switch parsed {
        case .success where changesKey:
            Text("This repository is already in the list, with another SSH key.").font(.caption).foregroundStyle(.secondary)
        case let .success(remote):
            Text(remote.gitURL).font(.caption.monospaced()).foregroundStyle(.secondary)
        case let .failure(err):
            Text(err.description).font(.caption).foregroundStyle(.red)
        case nil:
            Text("SSH or HTTPS address, or owner/repo for GitHub").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var parsedRemote: RemoteURL? {
        if case let .success(remote) = parsed { return remote }
        return nil
    }

    private func runCheck() async {
        guard parsedRemote != nil else { return }
        checking = true
        defer { checking = false }
        error = nil
        let (address, keyPath) = (address, keyPath)
        do {
            let result = try await model.checkAccess(address: address, keyPath: keyPath)
            // It says nothing about what was picked meanwhile.
            if (address, keyPath) == (self.address, self.keyPath) { check = result }
        } catch { self.error = "\(error)" }
    }

    private func finish() {
        if let project {
            model.changeKey(of: project.id, to: keyPath)
            onDone(project.id)
            dismiss()
            return
        }
        Task {
            do {
                let project = try await model.addProject(address: address, keyPath: keyPath)
                onDone(project.id)
                dismiss()
            } catch { self.error = "\(error)" }
        }
    }
}

private struct CheckRow: View {
    let result: Result<String, Error>

    var body: some View {
        switch result {
        case let .success(text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case let .failure(error):
            Label { Text(verbatim: String(describing: error)).textSelection(.enabled) } icon: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            }
            .font(.callout)
        }
    }
}
