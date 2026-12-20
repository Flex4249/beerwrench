import SwiftUI
import IPAToolKit
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Small helpers

extension View {
    /// Disables autocapitalization/autocorrect on iOS; plain on macOS.
    @ViewBuilder func plainTextInput() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        self.autocorrectionDisabled()
        #endif
    }
}

struct PlatformMenu: View {
    @Binding var platform: Platform?
    var body: some View {
        Picker(selection: $platform) {
            Text("All platforms").tag(Platform?.none)
            ForEach(Platform.allCases) { Text($0.displayName).tag(Platform?.some($0)) }
        } label: {
            Label("Platform", systemImage: "line.3.horizontal.decrease.circle")
        }
        .pickerStyle(.menu)
    }
}

struct AppRow: View {
    let app: AppInfo
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline)
                Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(app.version.isEmpty ? "" : "v\(app.version)").font(.subheadline)
                Text(app.price == 0 ? "Free" : String(format: "$%.2f", app.price))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

// MARK: - Login

struct LoginView: View {
    @EnvironmentObject var session: Session
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "arrow.down.app").font(.system(size: 44)).padding(.top, 30)
                Text("Sign in with your Apple ID").font(.title2.bold())
                TextField("Apple ID", text: $email)
                    .textFieldStyle(.roundedBorder).plainTextInput()
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    #endif
                SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                if session.needsTwoFactor {
                    TextField("6-digit 2FA code", text: $code)
                        .textFieldStyle(.roundedBorder).plainTextInput()
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                }
                if let msg = session.errorMessage {
                    Text(msg).foregroundStyle(.red).font(.callout).multilineTextAlignment(.center)
                }
                Button {
                    Task { await session.login(email: email, password: password, code: code) }
                } label: {
                    if session.isBusy { ProgressView().controlSize(.small) } else { Text("Sign In").frame(maxWidth: 200) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(email.isEmpty || password.isEmpty || session.isBusy)
                Text("Credentials are handed to ipatool, which keeps its session in the keychain. The first sign-in can take a few minutes.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 360)
            .padding(30)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Library (apps owned by the account)

struct LibraryView: View {
    @EnvironmentObject var session: Session
    @State private var apps: [AppInfo] = []
    @State private var page = 1
    @State private var total = 0
    @State private var platform: Platform?
    @State private var filter = ""
    @State private var loading = false
    @State private var error: String?
    @State private var selected: AppInfo?

    private var shown: [AppInfo] {
        filter.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(filter) || $0.bundleID.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(shown) { app in
                Button { selected = app } label: { AppRow(app: app) }.buttonStyle(.plain)
            }
            if apps.count < total {
                Button("Load more (\(apps.count) of \(total))") { Task { await load(reset: false) } }
            }
        }
        .overlay { if loading && apps.isEmpty { ProgressView() } }
        .searchable(text: $filter, prompt: "Filter my apps")
        .navigationTitle("My Apps")
        .toolbar {
            ToolbarItem { PlatformMenu(platform: $platform) }
            ToolbarItem {
                Button { Task { await load(reset: true) } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .task { if apps.isEmpty { await load(reset: true) } }
        .onChange(of: platform) { _ in Task { await load(reset: true) } }
        .sheet(item: $selected) { AppDetailView(app: $0) }
    }

    private func load(reset: Bool) async {
        loading = true; error = nil
        defer { loading = false }
        if reset { apps = []; page = 1 }
        do {
            let result = try await session.client.purchases(page: page, pageSize: 100, platform: platform)
            apps += result.apps
            total = result.totalCount
            page += 1
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Search

struct SearchView: View {
    @EnvironmentObject var session: Session
    @State private var term = ""
    @State private var limit = 25
    @State private var platform: Platform?
    @State private var results: [AppInfo] = []
    @State private var loading = false
    @State private var error: String?
    @State private var selected: AppInfo?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(results) { app in
                Button { selected = app } label: { AppRow(app: app) }.buttonStyle(.plain)
            }
        }
        .overlay {
            if loading { ProgressView() }
            else if results.isEmpty && error == nil {
                Text("Search the App Store").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $term, prompt: "Search the App Store")
        .onSubmit(of: .search) { Task { await run() } }
        .navigationTitle("Search")
        .toolbar {
            ToolbarItem { PlatformMenu(platform: $platform) }
            ToolbarItem {
                Picker("Results", selection: $limit) {
                    ForEach([10, 25, 50], id: \.self) { Text("\($0) results").tag($0) }
                }
                .pickerStyle(.menu)
            }
        }
        .sheet(item: $selected) { AppDetailView(app: $0) }
    }

    private func run() async {
        guard !term.isEmpty else { return }
        loading = true; error = nil
        defer { loading = false }
        do { results = try await session.client.search(term, limit: limit, platform: platform) }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - App detail: download latest or a specific version

struct AppDetailView: View {
    let app: AppInfo
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    @AppStorage("downloadFolder") private var folder = NSHomeDirectory() + "/Downloads"   // macOS only

    @State private var versionIDs: [String] = []
    @State private var metadata: [String: VersionMetadata] = [:]
    @State private var inFlight: Set<String> = []
    @State private var versionFilter = ""
    @State private var acquireLicense = false
    @State private var loadingVersions = false
    @State private var downloading: String?     // "latest" or a version ID
    @State private var message: String?
    @State private var lastFile: String?
    @State private var error: String?

    private var destination: URL {
        #if os(macOS)
        URL(fileURLWithPath: folder, isDirectory: true)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
    }

    private var filteredIDs: [String] {
        let sorted = versionIDs.sorted { (Int64($0) ?? 0) > (Int64($1) ?? 0) }   // newest first
        guard !versionFilter.isEmpty else { return sorted }
        return sorted.filter { id in
            id.contains(versionFilter) ||
            (metadata[id]?.displayVersion.localizedCaseInsensitiveContains(versionFilter) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(app.bundleID).font(.callout)
                    Text("App ID \(app.id)").font(.caption).foregroundStyle(.secondary)
                }

                Section("Download") {
                    #if os(macOS)
                    HStack {
                        Text("Save to").foregroundStyle(.secondary)
                        Text(folder).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…", action: chooseFolder)
                    }
                    #else
                    Text("IPAs are saved to this app's Documents folder, which shows up in the Files app.")
                        .font(.caption).foregroundStyle(.secondary)
                    #endif
                    Toggle("Get a license first if not owned (free apps only)", isOn: $acquireLicense)
                    Button { Task { await download(versionID: nil) } } label: {
                        HStack {
                            Label("Download latest IPA (v\(app.version))", systemImage: "arrow.down.circle")
                            Spacer()
                            if downloading == "latest" { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(downloading != nil)

                    if let message {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message).font(.callout)
                            if let lastFile {
                                ShareLink(item: URL(fileURLWithPath: lastFile)) {
                                    Label("Share / save IPA", systemImage: "square.and.arrow.up")
                                }
                                #if os(macOS)
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: lastFile)])
                                }
                                #endif
                            }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                }

                Section {
                    HStack {
                        Button(versionIDs.isEmpty ? "Load versions" : "Reload") { Task { await loadVersions() } }
                            .disabled(loadingVersions)
                        if loadingVersions { ProgressView().controlSize(.small) }
                        Spacer()
                        if !versionIDs.isEmpty {
                            Button("Look up all version numbers") { Task { await loadAllMetadata() } }
                        }
                    }
                    ForEach(filteredIDs, id: \.self) { id in
                        versionRow(id)
                    }
                } header: {
                    Text("Versions")
                } footer: {
                    if !versionIDs.isEmpty {
                        Text("\(versionIDs.count) versions. Version numbers are fetched one request each as rows appear; use \"Look up all\" first if you want to filter by version number.")
                    }
                }
            }
            .searchable(text: $versionFilter, prompt: "Filter versions")
            .navigationTitle(app.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 640)
        #endif
    }

    private func versionRow(_ id: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let m = metadata[id] {
                    Text("v\(m.displayVersion)").font(.body.bold())
                    if let d = m.releaseDate {
                        Text("Released \(d.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(inFlight.contains(id) ? "Looking up…" : "—").foregroundStyle(.secondary)
                }
                Text("ID \(id)").font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            if downloading == id { ProgressView().controlSize(.small) }
            Button("Download") { Task { await download(versionID: id) } }
                .buttonStyle(.bordered)
                .disabled(downloading != nil)
        }
        .task { await loadMetadata(id) }
    }

    // MARK: actions

    #if os(macOS)
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
    #endif

    private func loadVersions() async {
        loadingVersions = true; error = nil
        defer { loadingVersions = false }
        do { versionIDs = try await session.client.versionIDs(appID: app.id) }
        catch { self.error = error.localizedDescription }
    }

    private func loadMetadata(_ id: String) async {
        guard metadata[id] == nil, !inFlight.contains(id) else { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        if let m = try? await session.client.versionMetadata(appID: app.id, versionID: id) {
            metadata[id] = m
        }
    }

    private func loadAllMetadata() async {
        await withTaskGroup(of: Void.self) { group in
            for id in versionIDs { group.addTask { await loadMetadata(id) } }
        }
    }

    private func download(versionID: String?) async {
        downloading = versionID ?? "latest"; error = nil; message = nil; lastFile = nil
        defer { downloading = nil }
        do {
            let result = try await session.client.download(
                appID: app.id,
                versionID: versionID,
                destination: destination,
                acquireLicenseIfNeeded: acquireLicense)
            message = "Saved \((result.outputPath as NSString).lastPathComponent)"
            lastFile = result.outputPath
        } catch { self.error = error.localizedDescription }
    }
}
