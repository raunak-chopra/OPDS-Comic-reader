import SwiftUI
import SwiftData

struct OPDSServersView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \OPDSServer.createdAt, order: .reverse) private var servers: [OPDSServer]

    @State private var showingAddServer = false
    @State private var serverToEdit: OPDSServer?

    let onOpenBook: (ComicBook) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if servers.isEmpty {
                    ContentUnavailableView {
                        Label("No OPDS Servers", systemImage: "server.rack")
                    } description: {
                        Text("Add your Komga or OPDS 1.2 server to browse libraries, stream pages instantly, or download issues for offline reading.")
                    } actions: {
                        Button("Add Komga / OPDS Server") {
                            showingAddServer = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        Section {
                            ForEach(servers) { server in
                                if let catalogURL = server.catalogURL {
                                    NavigationLink {
                                        OPDSBrowserView(
                                            server: server,
                                            feedURL: catalogURL,
                                            title: server.name,
                                            onOpenBook: onOpenBook
                                        )
                                    } label: {
                                        serverRow(server)
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            deleteServer(server)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                        Button {
                                            serverToEdit = server
                                        } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        .tint(.blue)
                                    }
                                }
                            }
                        } header: {
                            Text("Connected Servers")
                        } footer: {
                            Text("Komga servers support instant OPDS-PSE page streaming as well as full CBZ/CBR offline downloads.")
                        }
                    }
                }
            }
            .navigationTitle("OPDS Servers")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddServer = true
                    } label: {
                        Label("Add Server", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAddServer) {
                AddEditServerSheet(existingServer: nil)
            }
            .sheet(item: $serverToEdit) { server in
                AddEditServerSheet(existingServer: server)
            }
        }
    }

    private func serverRow(_ server: OPDSServer) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(server.name)
                    .font(.headline)
                Text(server.catalogURL?.absoluteString ?? server.baseURLString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(server.authMethod == .none ? "Open" : server.authMethod == .apiKey ? "API Key" : "Auth")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .padding(.vertical, 4)
    }

    private func deleteServer(_ server: OPDSServer) {
        KeychainService.deleteSecret(forServerID: server.id)
        modelContext.delete(server)
        try? modelContext.save()
    }
}

struct AddEditServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let existingServer: OPDSServer?

    @State private var name: String = "Komga"
    @State private var baseURLString: String = "http://"
    @State private var catalogPath: String = "/opds/v1.2/catalog"
    @State private var authMethod: AuthMethod = .basic
    @State private var username: String = ""
    @State private var secret: String = ""

    @State private var isTesting = false
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Server Details") {
                    TextField("Server Name (e.g. Home Komga)", text: $name)
                    TextField("Server URL (e.g. http://192.168.1.10:25600)", text: $baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("OPDS Path", text: $catalogPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Picker("Authentication", selection: $authMethod) {
                        ForEach(AuthMethod.allCases) { method in
                            Text(method.rawValue).tag(method)
                        }
                    }

                    if authMethod == .basic {
                        TextField("Email / Username", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $secret)
                    } else if authMethod == .apiKey {
                        SecureField("Komga API Key (X-API-Key)", text: $secret)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Credentials")
                } footer: {
                    Text("Credentials are stored securely in your iPad's Keychain.")
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .padding(.trailing, 6)
                            } else {
                                Image(systemName: "bolt.horizontal.circle")
                            }
                            Text(isTesting ? "Testing Connection..." : "Test Connection")
                        }
                    }
                    .disabled(isTesting || resolvedPreviewURL == nil)

                    if let testStatusMessage {
                        Label(
                            testStatusMessage,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(testSucceeded ? .green : .orange)
                    }
                }
            }
            .navigationTitle(existingServer == nil ? "Add OPDS Server" : "Edit Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveServer() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || resolvedPreviewURL == nil)
                }
            }
            .onAppear {
                if let server = existingServer {
                    name = server.name
                    baseURLString = server.baseURLString
                    catalogPath = server.catalogPath
                    authMethod = server.authMethod
                    username = server.username
                    secret = KeychainService.loadSecret(forServerID: server.id) ?? ""
                }
            }
        }
    }

    private var resolvedPreviewURL: URL? {
        let temp = OPDSServer(name: name, baseURLString: baseURLString, catalogPath: catalogPath)
        return temp.catalogURL
    }

    private func testConnection() async {
        guard let url = resolvedPreviewURL else { return }
        isTesting = true
        testStatusMessage = nil
        defer { isTesting = false }

        let creds = ServerCredentials(
            serverID: existingServer?.id ?? UUID(),
            authMethod: authMethod,
            username: username,
            secret: secret
        )
        do {
            let feed = try await OPDSClient.shared.fetchFeed(url: url, credentials: creds)
            testSucceeded = true
            testStatusMessage = "Connected to \"\(feed.title)\" (\(feed.entries.count) items)."
        } catch {
            testSucceeded = false
            testStatusMessage = error.localizedDescription
        }
    }

    private func saveServer() {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedPath = catalogPath.trimmingCharacters(in: .whitespacesAndNewlines)

        if let existing = existingServer {
            existing.name = cleanedName
            existing.baseURLString = cleanedURL
            existing.catalogPath = cleanedPath
            existing.authMethod = authMethod
            existing.username = username
            KeychainService.saveSecret(secret, forServerID: existing.id)
        } else {
            let server = OPDSServer(
                name: cleanedName,
                baseURLString: cleanedURL,
                catalogPath: cleanedPath,
                authMethod: authMethod,
                username: username
            )
            modelContext.insert(server)
            KeychainService.saveSecret(secret, forServerID: server.id)
        }
        try? modelContext.save()
        dismiss()
    }
}
