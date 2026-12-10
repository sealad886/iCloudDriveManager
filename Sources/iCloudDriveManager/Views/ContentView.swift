import DriveCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: DriveViewModel
    @State private var section: DriveSection? = .systemDownloads
    @State private var search = ""
    @State private var selectedIDs = Set<String>()
    @State private var showingInspector = false
    @State private var showingHelp = false

    private var connected: Bool { model.rootURL != nil }

    var body: some View {
        NavigationSplitView {
            DriveSidebar(section: $section)
                .navigationSplitViewColumnWidth(min: 225, ideal: 250, max: 310)
        } detail: {
            VStack(spacing: 0) {
                ActionModeBanner(isDryRun: model.isDryRun)
                if let notice = model.notice, connected, section != .systemDownloads {
                    NoticeStrip(symbol: "info.circle", title: notice, tint: .secondary)
                }
                if connected, let summary = model.downloadStopSummary {
                    NoticeStrip(symbol: "stop.circle", title: "Download stops · \(summary)", tint: .secondary)
                }
                if let summary = model.downloadGroupStopSummary {
                    HStack(spacing: 10) {
                        if model.isStoppingDownloadGroup {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "stop.circle")
                        }
                        Text(summary)
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if model.isStoppingDownloadGroup {
                            Button("Stop checking", action: model.cancelDownloadGroup)
                                .help("End the remaining checks for this group")
                        }
                    }
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(.quaternary.opacity(0.2))
                }
                if section == .systemDownloads || section == nil {
                    SystemDownloadsView(search: $search)
                } else if connected {
                    FileOverviewView(
                        section: section ?? .all,
                        search: search,
                        selectedIDs: $selectedIDs,
                        showingInspector: $showingInspector
                    )
                    .id(model.rootURL)
                } else {
                    WelcomeView()
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(section?.title ?? BrandTheme.productName)
            .searchable(text: $search, placement: .toolbar, prompt: "Search files and folders")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(action: model.chooseFolder) {
                        Label("Choose folder", systemImage: "folder.badge.plus")
                    }
                    .help("Choose an iCloud Drive folder to observe")
                    .keyboardShortcut("o", modifiers: [.command])
                    Button {
                        if section == .systemDownloads || section == nil {
                            model.refreshSystemTransfers()
                        } else {
                            model.refresh()
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(!connected && section != .systemDownloads && section != nil)
                    .keyboardShortcut("r", modifiers: [.command])
                    .help("Refresh the current view's macOS observations")
                    Button {
                        showingInspector.toggle()
                    } label: {
                        Label("File details", systemImage: "sidebar.right")
                    }
                    .disabled(!connected || section == .systemDownloads || section == nil)
                    .help("Show selected file details")
                    Button {
                        showingHelp.toggle()
                    } label: {
                        Label("About sync information", systemImage: "questionmark.circle")
                    }
                    .help("Learn what macOS reports")
                }
            }
            .inspector(isPresented: $showingInspector) {
                FileInspectorView(items: model.files(for: selectedIDs))
                    .inspectorColumnWidth(min: 250, ideal: 270, max: 330)
            }
            .popover(isPresented: $showingHelp) {
                SyncHelpView()
            }
        }
        .tint(BrandTheme.accent)
        .frame(minWidth: 980, maxWidth: .infinity, minHeight: 640, maxHeight: .infinity, alignment: .top)
        .alert(
            "Unable to complete action",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: model.rootURL) { _, _ in
            selectedIDs.removeAll()
            section = .systemDownloads
            showingInspector = false
        }
        .onChange(of: section) { _, destination in
            if destination == .systemDownloads {
                showingInspector = false
            }
        }
    }
}

private struct SyncHelpView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("A clearer view of iCloud Drive", systemImage: "info.circle")
                .font(.headline)
            Text(
                "This app observes the file metadata macOS makes available in your selected folder. Indexing, provider support, permissions, and network availability can affect which files and states appear."
            )
            Text(
                "System downloads lists the File Provider snapshot across your iCloud Drive locations. Published transfer batches and other diagnostic counts can overlap with that list."
            )
            Text(
                "Use Stop downloads in All Files or Sync Activity to check all, queued, or active downloads in the current view and search."
            )
            Text(
                "The app starts in read-only mode. Turn on Allow Stops in Settings to ask macOS to stop eligible downloads."
            )
            Text(
                "An empty list does not prove that your drive is fully synced. Check Finder for additional information, conflicts, and account or storage issues."
            )
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 13))
        .padding(22)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }
}
