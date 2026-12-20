import SwiftUI
import IPAToolKit

/// Entry point shared by the macOS and iOS apps.
public struct RootView: View {
    @StateObject private var session = Session()

    public init() {}

    public var body: some View {
        Group {
            if session.restoring {
                ProgressView("Starting…")
            } else if session.account == nil {
                LoginView()
            } else {
                MainView()
            }
        }
        .environmentObject(session)
        .task { await session.restore() }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case library, search, account
    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: return "My Apps"
        case .search:  return "Search"
        case .account: return "Account"
        }
    }
    var icon: String {
        switch self {
        case .library: return "square.stack"
        case .search:  return "magnifyingglass"
        case .account: return "person.crop.circle"
        }
    }
}

struct MainView: View {
    @State private var selection: AppTab? = .library

    var body: some View {
        #if os(macOS)
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(AppTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.icon).tag(tab)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            NavigationStack { content(for: selection ?? .library) }
                .id(selection)
        }
        #else
        TabView {
            ForEach(AppTab.allCases) { tab in
                NavigationStack { content(for: tab) }
                    .tabItem { Label(tab.title, systemImage: tab.icon) }
            }
        }
        #endif
    }

    @ViewBuilder
    private func content(for tab: AppTab) -> some View {
        switch tab {
        case .library: LibraryView()
        case .search:  SearchView()
        case .account: AccountView()
        }
    }
}

struct AccountView: View {
    @EnvironmentObject var session: Session

    var body: some View {
        Form {
            Section("Signed in as") {
                Text(session.account?.name ?? "")
                Text(session.account?.email ?? "").foregroundStyle(.secondary)
            }
            Section {
                Button("Sign Out", role: .destructive) { Task { await session.logout() } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Account")
    }
}
