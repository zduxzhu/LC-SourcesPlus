import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var downloads = DownloadManager.shared
    @Environment(\.openURL) private var openURL
    @State private var showingInstalledDiagnostics = false
    @State private var installFailureEntry: AppEntry?
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var selectedSource: String? // nil = all sources
    @State private var selectedCategory: String? // nil = all categories
    @State private var onlyUpdates = false
    @State private var selectedEntry: AppEntry?
    @State private var selectedLocalApp: InstalledApp?
    @State private var showingAddSource = false
    @State private var showingAdvanced = false
    @State private var showingHistory = false
    @State private var ignoreAllCount: Int?
    @State private var clearIgnoresCount: Int?
    @State private var visibleAppCount = 50
    private let appPageSize = 50

    /// Sentinel selection for the leading "已安装" chip (not a real category).
    private static let installedCategory = "__installed__"
    private static let favoritesCategory = "__favorites__"

    /// Everything the list UI needs, derived in ONE pass over entries.
    /// Previously baseEntries/categoryCounts/installedCount/
    /// favoritesCount/filteredEntries each re-filtered the whole list
    /// (and rebuilt search haystacks) on every body evaluation, which
    /// froze scrolling while sources refreshed.
    private struct Derived {
        var baseCount = 0
        var installedCount = 0
        var favoritesCount = 0
        var categoryCounts: [(name: String, count: Int)] = []
        var filtered: [AppEntry] = []
        var localInstalled: [InstalledApp] = []
    }

    private func derive() -> Derived {
        var derived = Derived()
        var counts: [String: Int] = [:]
        var base: [AppEntry] = []
        base.reserveCapacity(state.entries.count)
        let query = searchText.lowercased()
        var installedIDs: Set<String> = []
        for entry in state.entries {
            if onlyUpdates && entry.updateInfo == nil { continue }
            if let selectedSource, entry.sourceName != selectedSource { continue }
            if !query.isEmpty && !entry.searchHaystack.contains(query) { continue }
            base.append(entry)
            // Same app in multiple sources counts once.
            if entry.isInstalled,
               installedIDs.insert(entry.app.bundleIdentifier.lowercased()).inserted {
                derived.installedCount += 1
            }
            if entry.isFavorite { derived.favoritesCount += 1 }
            if let category = entry.categoryName {
                counts[category, default: 0] += 1
            }
        }
        derived.baseCount = base.count
        derived.categoryCounts = counts
            .map { (name: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name < $1.name
            }
        let filtered: [AppEntry]
        switch selectedCategory {
        case nil:
            filtered = base
        case Self.installedCategory:
            // One card per installed app; duplicates from other
            // sources keep the entry with the highest version.
            var bestByID: [String: AppEntry] = [:]
            for entry in base where entry.isInstalled {
                let id = entry.app.bundleIdentifier.lowercased()
                if let existing = bestByID[id] {
                    let newVersion = entry.latestVersion?.version ?? ""
                    let oldVersion = existing.latestVersion?.version ?? ""
                    if VersionComparator.compare(newVersion, oldVersion) != .orderedDescending {
                        continue
                    }
                }
                bestByID[id] = entry
            }
            filtered = Array(bestByID.values)
        case Self.favoritesCategory:
            filtered = base.filter(\.isFavorite)
        default:
            filtered = base.filter { $0.categoryName == selectedCategory }
        }
        derived.filtered = EntrySorting.sorted(filtered, order: state.sortOrder)
        // Installed apps not matched to any source entry (respecting
        // learned aliases) still show in the Installed category,
        // even with no sources at all.
        if !onlyUpdates,
           selectedSource == nil {
            var matched = Set<String>()
            for entry in state.entries {
                if let installed = entry.installed {
                    for id in installed.allBundleIdentifiers {
                        matched.insert(BundleID.normalized(id))
                    }
                }
                if let actual = BundleIDAliases.actual(
                    forSource: entry.app.bundleIdentifier) {
                    matched.insert(BundleID.normalized(actual))
                }
            }
            var seen = Set<String>()
            derived.localInstalled = state.installedApps.filter { app in
                let ids = app.allBundleIdentifiers.map(BundleID.normalized)
                guard !ids.contains(where: matched.contains),
                      seen.insert(ids.first ?? "").inserted else { return false }
                if !query.isEmpty {
                    let haystack = (app.name + " " + app.bundleIdentifier).lowercased()
                    if !haystack.contains(query) { return false }
                }
                return true
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            derived.installedCount += derived.localInstalled.count
        }
        return derived
    }

    var body: some View {
        let derived = derive()
        return NavigationStack {
            mainStack(derived)
                .toolbar(.hidden, for: .navigationBar)
                .onChange(of: searchText) { _ in visibleAppCount = appPageSize }
                .onChange(of: selectedSource) { _ in visibleAppCount = appPageSize }
                .onChange(of: selectedCategory) { _ in visibleAppCount = appPageSize }
                .onChange(of: onlyUpdates) { _ in visibleAppCount = appPageSize }
                .onChange(of: state.sortOrder) { _ in visibleAppCount = appPageSize }
                .onChange(of: state.entries.count) { _ in visibleAppCount = appPageSize }
            .sheet(isPresented: $showingInstalledDiagnostics) {
                InstalledDiagnosticsView()
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedEntry != nil },
                set: { if !$0 { selectedEntry = nil } }
            )) {
                if let entry = selectedEntry {
                    AppDetailView(entry: entry)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedLocalApp != nil },
                set: { if !$0 { selectedLocalApp = nil } }
            )) {
                if let app = selectedLocalApp {
                    LocalInstalledDetailView(app: app)
                }
            }
            .sheet(isPresented: $showingHistory) {
                HistoryView()
                    .environmentObject(state)
            }
            .alert(L10n.t("忽略所有更新", "Ignore All Updates"), isPresented: Binding(
                get: { ignoreAllCount != nil },
                set: { if !$0 { ignoreAllCount = nil } }
            )) {
                Button(L10n.t("忽略", "Ignore")) {
                    state.ignoreAllUpdates()
                    ignoreAllCount = nil
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {
                    ignoreAllCount = nil
                }
            } message: {
                Text(L10n.t("忽略当前 \(ignoreAllCount ?? 0) 个更新？之后这些 App 发布更新的版本时仍会提示。",
                            "Ignore the current \(ignoreAllCount ?? 0) update(s)? Newer releases of these apps will still prompt."))
            }
            .alert(L10n.t("清除全部忽略", "Clear All Ignored"), isPresented: Binding(
                get: { clearIgnoresCount != nil },
                set: { if !$0 { clearIgnoresCount = nil } }
            )) {
                Button(L10n.t("清除", "Clear"), role: .destructive) {
                    state.clearAllIgnoredUpdates()
                    clearIgnoresCount = nil
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {
                    clearIgnoresCount = nil
                }
            } message: {
                Text(L10n.t("清除全部 \(clearIgnoresCount ?? 0) 条忽略记录？仍为最新版本的更新会重新提示。",
                            "Clear all \(clearIgnoresCount ?? 0) ignored record(s)? Updates that are still the latest version will prompt again."))
            }
            .sheet(isPresented: $showingAddSource) {
                ManageSourcesView()
                    .environmentObject(state)
            }
            .sheet(isPresented: $showingAdvanced) {
                AdvancedOptionsView()
            }
            .alert(L10n.t("无法调起安装", "Couldn't Start Install"), isPresented: Binding(
                get: { installFailureEntry != nil },
                set: { if !$0 { installFailureEntry = nil } }
            )) {
                Button(L10n.t("复制下载链接", "Copy Download Link")) {
                    if let url = installFailureEntry?.downloadURL {
                        UIPasteboard.general.string = url.absoluteString
                    }
                    installFailureEntry = nil
                }
                Button(L10n.t("好", "OK"), role: .cancel) { installFailureEntry = nil }
            } message: {
                Text(L10n.t("未能调起主 LiveContainer 安装。\n\n\(InstallLauncher.guidanceText)\n\n也可以复制下载链接后手动在主 LiveContainer 中安装。", "Couldn't start installation in the primary LiveContainer.\n\n\(InstallLauncher.guidanceText)\n\nYou can also copy the download link and install manually in the primary LiveContainer."))
            }
        }
    }

    /// Dismiss the keyboard when the search field is empty, so
    /// scrolling the list or leaving the Sources tab does not leave
    /// the keyboard covering the screen. With text entered the
    /// keyboard stays, since the user is mid-search.
    private func dismissKeyboardIfSearchEmpty() {
        guard searchText.isEmpty else { return }
        searchFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil)
    }

    @ViewBuilder
    private func mainStack(_ derived: Derived) -> some View {
        VStack(spacing: 0) {
            dylibHeader
            dylibSearchField
            filterBar
            if state.isRefreshing && !state.entries.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在更新源…", "Updating sources…"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 4)
            }
            // Always visible: with zero sources the Installed tab
            // is the only way to reach local app cards.
            categoryChips(derived)
            content(derived)
                // Horizontal swipe cycles categories (wrapping both
                // ways). Simultaneous so list scrolling and card taps
                // keep working; only a clearly horizontal drag counts.
                // Attached to content (list AND empty states) so an
                // empty category can be swiped out of; the chip strip
                // above keeps its own horizontal scrolling.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 30)
                        .onEnded { value in
                            switchCategory(translation: value.translation,
                                           derived: derived)
                        }
                )
        }
        .background(Color(.systemGroupedBackground))
        .onReceive(NotificationCenter.default.publisher(
            for: Notification.Name("SourcesPlusTabWillHide"))) { _ in
            dismissKeyboardIfSearchEmpty()
        }
    }

    /// Menu (+) and refresh actions in the custom header.
    @ViewBuilder
    private var headerActions: some View {
        Menu {
            Button {
                showingAddSource = true
            } label: {
                Label(L10n.t("管理源", "Manage Sources"), systemImage: "list.bullet.rectangle")
            }
            Button {
                showingHistory = true
            } label: {
                Label(L10n.t("历史记录", "History"),
                      systemImage: "clock.arrow.circlepath")
            }
            if state.updateCount > 0 {
                Button {
                    ignoreAllCount = state.updateCount
                } label: {
                    Label(L10n.t("忽略所有更新（\(state.updateCount)）", "Ignore All Updates (\(state.updateCount))"),
                          systemImage: "bell.slash")
                }
            } else if !state.ignoredVersions.isEmpty {
                Button {
                    clearIgnoresCount = state.ignoredVersions.count
                } label: {
                    Label(L10n.t("清除全部忽略（\(state.ignoredVersions.count)）", "Clear All Ignored (\(state.ignoredVersions.count))"),
                          systemImage: "bell")
                }
            }
            Button {
                showingInstalledDiagnostics = true
            } label: {
                Label(L10n.t("已安装识别诊断", "Installed Detection Diagnostics"), systemImage: "stethoscope")
            }
            Button {
                showingAdvanced = true
            } label: {
                Label(L10n.t("高级选项", "Advanced"), systemImage: "gearshape.2")
            }
            Divider()
            Button {
                if let url = URL(string: "https://github.com/HHYWYH/LC-SourcesPlus") {
                    openURL(url)
                }
            } label: {
                Label(L10n.t("支持作者 · GitHub 点 Star", "Support the Author · Star on GitHub"), systemImage: "star.fill")
            }
            Text("v2.0.0 (86)")
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .center)
        } label: {
            Image(systemName: "plus.circle")
        }
        Button {
            Task { await state.load(forceNetwork: true) }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .disabled(state.isLoading)
    }

    private var dylibHeader: some View {
        HStack(alignment: .center) {
            Text(L10n.t("源+", "Sources+"))
                .font(.largeTitle.weight(.bold))
            Spacer()
            HStack(spacing: 20) {
                headerActions
            }
            .font(.title3)
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var dylibSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(text: $searchText, prompt: Text(L10n.t("搜索 App、开发者或 Bundle ID", "Search apps, developers, or Bundle ID"))) { EmptyView() }
                .autocorrectionDisabled()
                .focused($searchFocused)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemFill), in: Capsule())
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
    private var filterBar: some View {
        HStack(spacing: 12) {
            Menu {
                Button(L10n.t("全部源", "Sources")) { selectedSource = nil }
                ForEach(state.sourceNames, id: \.self) { name in
                    Button(name) { selectedSource = name }
                }
            } label: {
                Label(selectedSource ?? L10n.t("全部源", "Sources"), systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1)
            }
            Menu {
                ForEach(EntrySortOrder.allCases, id: \.self) { order in
                    Button {
                        state.setSortOrder(order)
                    } label: {
                        if state.sortOrder == order {
                            Label(order.title, systemImage: "checkmark")
                        } else {
                            Text(order.title)
                        }
                    }
                }
            } label: {
                Label(state.sortOrder.title, systemImage: "arrow.up.arrow.down")
                    .lineLimit(1)
            }
            Spacer()
            Toggle(isOn: $onlyUpdates) { Text(L10n.t("仅看可更新", "Updates Only")) }
                .toggleStyle(.switch)
                .fixedSize()
        }
        .font(.subheadline)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// Stable ScrollViewReader ids for the category chips.
    private func chipID(for category: String?) -> String {
        switch category {
        case Self.installedCategory: return "chip-installed"
        case Self.favoritesCategory: return "chip-favorites"
        case nil: return "chip-all"
        default: return "chip-category-\(category ?? "")"
        }
    }

    /// Swipe left/right to move through [已安装, 收藏, 全部, categories…],
    /// wrapping around at both ends (past the last category wraps back
    /// to 已安装, and vice versa).
    private func switchCategory(translation: CGSize, derived: Derived) {
        let dx = translation.width, dy = translation.height
        guard abs(dx) > 60, abs(dx) > abs(dy) * 1.5 else { return }
        let tabs: [String?] = [Self.installedCategory] + (derived.favoritesCount > 0 ? [Self.favoritesCategory] : []) + [nil]
            + derived.categoryCounts.map { $0.name as String? }
        guard tabs.count > 1 else { return }
        let index = tabs.firstIndex(of: selectedCategory) ?? 2
        let next = (index + (dx < 0 ? 1 : -1) + tabs.count) % tabs.count
        // Instant switch: animating the assignment cross-faded old
        // and new cards (ghosting). Chip-bar scroll still animates
        // via onChange.
        selectedCategory = tabs[next]
    }

    private func categoryChips(_ derived: Derived) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    categoryChip(title: L10n.t("已安装", "Installed"), count: derived.installedCount,
                                 isSelected: selectedCategory == Self.installedCategory) {
                        selectedCategory = Self.installedCategory
                    }
                    .id(chipID(for: Self.installedCategory))
                    if derived.favoritesCount > 0 {
                        categoryChip(title: L10n.t("收藏", "Favorites"), count: derived.favoritesCount,
                                     isSelected: selectedCategory == Self.favoritesCategory) {
                            selectedCategory = Self.favoritesCategory
                        }
                        .id(chipID(for: Self.favoritesCategory))
                    }
                    categoryChip(title: L10n.t("全部", "All"), count: derived.baseCount,
                                 isSelected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    .id(chipID(for: nil))
                    ForEach(derived.categoryCounts, id: \.name) { item in
                        categoryChip(title: item.name, count: item.count,
                                     isSelected: selectedCategory == item.name) {
                            selectedCategory = item.name
                        }
                        .id(chipID(for: item.name))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .onChange(of: derived.favoritesCount) { count in
                if count == 0 && selectedCategory == Self.favoritesCategory {
                    selectedCategory = nil
                }
            }
            .onChange(of: derived.categoryCounts.map(\.name)) { names in
                if let selected = selectedCategory,
                   selected != Self.installedCategory,
                   selected != Self.favoritesCategory,
                   !names.contains(selected) {
                    selectedCategory = nil
                }
            }
            .onChange(of: selectedCategory) { newValue in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(chipID(for: newValue), anchor: .center)
                }
            }
        }
    }

    private func categoryChip(title: String, count: Int, isSelected: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(title) (\(count))")
                .font(.subheadline)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(isSelected ? Color(red: 0.145, green: 0.569, blue: 1)
                                       : Color.secondary.opacity(0.12),
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func content(_ derived: Derived) -> some View {
        if state.isLoading && state.entries.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text(L10n.t("正在读取源…", "Loading sources…")).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.sourceURLs.isEmpty && selectedCategory == nil {
            emptyState(
                icon: "tray",
                title: L10n.t("没有找到源", "No Sources Found"),
                message: L10n.t("还没有添加源。点右上角菜单「管理源」添加源 URL。", "No sources yet. Use Manage Sources in the top-right menu to add a source URL."))
        } else if derived.filtered.isEmpty && derived.localInstalled.isEmpty && selectedCategory != nil {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } else if derived.filtered.isEmpty && derived.localInstalled.isEmpty {
            emptyState(
                icon: "magnifyingglass",
                title: onlyUpdates ? L10n.t("没有可更新的 App", "No Updates Available") : L10n.t("没有符合条件的 App", "No Matching Apps"),
                message: state.errors.isEmpty
                    ? L10n.t("试试调整搜索或筛选条件。", "Try adjusting your search or filters.")
                    : L10n.t("部分源读取失败：\n", "Some sources failed to load:\n") + state.errors.joined(separator: "\n"))
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(derived.filtered.prefix(visibleAppCount)) { entry in
                        AppCard(entry: entry,
                                showInstalledVersion: selectedCategory == Self.installedCategory,
                                downloadPhase: downloads.phase(
                                    for: entry.app.bundleIdentifier),
                                onOpen: { selectedEntry = entry },
                                onInstall: { install(entry) })
                            .equatable()
                            .contextMenu {
                                Button {
                                    state.toggleFavorite(entry)
                                } label: {
                                    Label(entry.isFavorite ? L10n.t("取消收藏", "Unfavorite") : L10n.t("收藏", "Favorites"),
                                          systemImage: entry.isFavorite
                                              ? "star.slash" : "star")
                                }
                                if entry.rawUpdateInfo != nil {
                                    if entry.updateIgnored {
                                        Button {
                                            state.unignoreUpdate(entry)
                                        } label: {
                                            Label(L10n.t("取消忽略此版本", "Unignore This Version"),
                                                  systemImage: "bell")
                                        }
                                    } else {
                                        Button {
                                            state.ignoreUpdate(entry)
                                        } label: {
                                            Label(L10n.t("忽略此版本", "Ignore This Version"),
                                                  systemImage: "bell.slash")
                                        }
                                    }
                                }
                            }
                    }
                    if visibleAppCount < derived.filtered.count {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(L10n.t("继续滚动以加载更多", "Scroll to load more"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .onAppear {
                            visibleAppCount = min(visibleAppCount + appPageSize,
                                                  derived.filtered.count)
                        }
                    }
                    ForEach(selectedCategory == Self.installedCategory ? derived.localInstalled : [], id: \.bundlePath) { app in
                        LocalInstalledCard(app: app) { selectedLocalApp = app }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .refreshable { await state.load(forceNetwork: true) }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { _ in dismissKeyboardIfSearchEmpty() }
            )
            .overlay(alignment: .bottom) {
                if !state.errors.isEmpty {
                    Text(L10n.t("\(state.errors.count) 个源读取失败，下拉可重试", "\(state.errors.count) source(s) failed to load — pull to retry"))
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 8)
                }
            }
        }
    }

    /// Card install button: install/update jumps straight to LiveContainer;
    /// an up-to-date installed app (or one without a download link) opens
    /// the detail sheet instead.
    private func install(_ entry: AppEntry) {
        // An in-flight download / ready file takes the tap first
        // (cancel / install), even for an up-to-date installed app.
        let phase = downloads.phase(for: entry.app.bundleIdentifier)
        if phase == nil, entry.isInstalled, entry.updateInfo == nil {
            selectedEntry = entry
        } else if let downloadURL = entry.downloadURL {
            InstallFlow.start(
                bundleIdentifier: entry.app.bundleIdentifier,
                downloadURL: downloadURL,
                noteLaunched: {
                    state.noteInstallLaunched(
                        bundleIdentifier: entry.app.bundleIdentifier,
                        expectedVersion: entry.latestVersion?.version,
                        expectedBuildVersion: entry.latestVersion?.buildVersion)
                },
                onFailure: { installFailureEntry = entry })
        } else {
            selectedEntry = entry
        }
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button(L10n.t("管理源", "Manage Sources")) { showingAddSource = true }
                Button(L10n.t("重试", "Retry")) { Task { await state.load(forceNetwork: true) } }
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Circular download progress: accent ring with the percentage in
/// the middle. Fraction 0 means no Content-Length (progress
/// unknown), so the ring spins as an indeterminate arc instead of
/// sitting at 0%.
struct DownloadProgressRing: View {
    let fraction: Double
    var color: Color = Color(red: 0.145, green: 0.569, blue: 1)
    var size: CGFloat = 32
    @State private var spinAngle = 0.0

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0,
                      to: fraction > 0
                          ? min(max(fraction, 0.02), 1) : 0.25)
                .stroke(color, style: StrokeStyle(
                    lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(fraction > 0 ? -90 : spinAngle))
                .animation(.linear(duration: 0.2), value: fraction)
            if fraction > 0 {
                Text("\(Int(fraction * 100))")
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.linear(duration: 1)
                .repeatForever(autoreverses: false)) {
                spinAngle = 360
            }
        }
        .accessibilityLabel(fraction > 0
            ? L10n.t("下载中 \(Int(fraction * 100))%，点按取消",
                     "Downloading \(Int(fraction * 100))%, tap to cancel")
            : L10n.t("下载中，点按取消", "Downloading, tap to cancel"))
    }
}

struct AppCard: View, Equatable {
    let entry: AppEntry
    var showNewBadge = true
    var showInstalledVersion = false
    var downloadPhase: DownloadManager.Phase?
    var onOpen: () -> Void
    var onInstall: () -> Void

    /// Closures capture the same entry, so entry + download phase
    /// decide: unchanged cards skip re-rendering during
    /// refresh/scroll, progress ticks still re-render their card.
    static func == (lhs: AppCard, rhs: AppCard) -> Bool {
        lhs.entry == rhs.entry && lhs.downloadPhase == rhs.downloadPhase
            && lhs.showInstalledVersion == rhs.showInstalledVersion
            && lhs.showNewBadge == rhs.showNewBadge
    }

    /// Installed category shows the actual installed version
    /// (with build when it differs); elsewhere the source latest.
    private var displayVersion: String? {
        if showInstalledVersion, let installed = entry.installed,
           let version = installed.version, !version.isEmpty {
            if let build = installed.buildVersion, !build.isEmpty, build != version {
                return "\(version) (\(build))"
            }
            return version
        }
        return entry.latestVersion?.version
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AppIcon(url: entry.iconURL, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.app.name)
                            .font(.headline)
                            .lineLimit(1)
                        if entry.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                        }
                        if showNewBadge && entry.showsNewBadge {
                            Text(L10n.t("新", "New"))
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red, in: Capsule())
                        }
                    }
                    if let developer = entry.app.developerName, !developer.isEmpty {
                        Text(developer)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let version = displayVersion {
                    Text("v\(version)")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }

            if let description = entry.shortDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if entry.updateIgnored, let update = entry.rawUpdateInfo {
                Label(L10n.t("已忽略 \(update.latestVersion) 更新", "Ignored \(update.latestVersion)"),
                      systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            } else if let update = entry.updateInfo {
                Label(L10n.t("可更新 \(update.installedVersion) → \(update.latestVersion)", "Update \(update.installedVersion) → \(update.latestVersion)"),
                      systemImage: "arrow.up.circle.fill")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.15), in: Capsule())
            }

            HStack(alignment: .center, spacing: 8) {
                metaLine
                Spacer(minLength: 8)
                installButton
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .fill(LinearGradient(
                        colors: [tintColor.opacity(0.07), Color.clear],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 2)
    }

    private var tintColor: Color {
        entry.updateInfo != nil ? .orange : Color(red: 0.145, green: 0.569, blue: 1)
    }

    private var metaLine: some View {
        HStack(spacing: 4) {
            if let category = entry.categoryName {
                Text(category)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color(red: 0.145, green: 0.569, blue: 1))
                Text("· " + entry.metaText)
                    .foregroundStyle(.secondary)
            } else {
                Text(entry.metaText)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    private var installButton: some View {
        Button(action: onInstall) {
            if case .downloading(let fraction) = downloadPhase {
                HStack(spacing: 6) {
                    DownloadProgressRing(fraction: fraction, size: 28)
                    Text(L10n.t("取消", "Cancel"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(installButtonForeground)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .background(installButtonBackground, in: Capsule())
            } else {
                Text(installButtonTitle)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(installButtonForeground)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(installButtonBackground, in: Capsule())
            }
        }
        .buttonStyle(.plain)
    }

    private var installButtonTitle: String {
        switch downloadPhase {
        case .downloading:
            // Ring button handles this state; title unused.
            return L10n.t("取消", "Cancel")
        case .ready:
            return L10n.t("安装", "Install")
        case .failed:
            return L10n.t("重试", "Retry")
        case nil:
            break
        }
        if entry.updateInfo != nil { return L10n.t("更新", "Update") }
        if entry.isInstalled { return L10n.t("已安装", "Installed") }
        return entry.downloadURL == nil ? L10n.t("详情", "Details") : L10n.t("+ 安装", "+ Install")
    }

    private var installButtonBackground: Color {
        if downloadPhase != nil { return Color(red: 0.145, green: 0.569, blue: 1).opacity(0.14) }
        if entry.updateInfo != nil { return Color.orange.opacity(0.18) }
        if entry.isInstalled { return Color.secondary.opacity(0.12) }
        return Color(red: 0.145, green: 0.569, blue: 1).opacity(0.14)
    }

    private var installButtonForeground: Color {
        if downloadPhase != nil { return Color(red: 0.145, green: 0.569, blue: 1) }
        if entry.updateInfo != nil { return .orange }
        if entry.isInstalled { return .secondary }
        return Color(red: 0.145, green: 0.569, blue: 1)
    }
}

struct AppIcon: View {
    let url: URL?
    var size: CGFloat = 48

    var body: some View {
        CachedAsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "app")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.22)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct AdvancedOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var silentInstall =
        AppDefaults.store.bool(forKey: "SilentInstallEnabled")
    @State private var confirmingEnable = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(L10n.t("静默安装（实验）", "Silent Install (Experimental)"), isOn: Binding(
                        get: { silentInstall },
                        set: { enabled in
                            if enabled {
                                confirmingEnable = true
                            } else {
                                silentInstall = false
                                AppDefaults.store.set(false, forKey: "SilentInstallEnabled")
                            }
                        }))
                    Text(L10n.t("覆盖更新时自动选择「替换现有应用」，装完自动跳回源+。仅对版本高于已装的更新生效；同 ID 多副本、隐藏应用验证、错误提示仍照常出现。",
                                "Automatically chooses Replace for updates and returns to Sources+ when done. Only for updates newer than the installed version; multiple copies, hidden-app authentication and errors still prompt."))
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text(L10n.t("安装", "Install"))
                }
            }
            .navigationTitle(L10n.t("高级选项", "Advanced"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
            .alert(L10n.t("开启静默安装（实验）？", "Enable Silent Install (Experimental)?"),
                   isPresented: $confirmingEnable) {
                Button(L10n.t("取消", "Cancel"), role: .cancel) {}
                Button(L10n.t("我了解风险，开启", "I Understand, Enable"),
                       role: .destructive) {
                    silentInstall = true
                    AppDefaults.store.set(true, forKey: "SilentInstallEnabled")
                }
            } message: {
                Text(L10n.t("更新将不再弹出替换确认。LiveContainer 会先删除旧版本再移入新包签名，签名失败时旧版本已经丢失且无法回滚。源被投毒或新版本有问题时也会无提示覆盖。仅建议配合可信源使用。",
                            "Updates will no longer ask before replacing. LiveContainer deletes the old version before moving and signing the new package, so a signing failure loses the working version with no rollback. A compromised source or broken update will also overwrite silently. Use only with trusted sources."))
            }
        }
    }
}

struct InstalledDiagnosticsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(header: Text(L10n.t("识别概况", "Detection Summary"))) {
                    LabeledContent {
                        Text(state.installedFromOfficialAPI
                             ? L10n.t("官方 API", "Official API")
                             : L10n.t("文件扫描", "File Scan"))
                    } label: { Text(L10n.t("已安装数据来源", "Installed Data Source")) }
                    LabeledContent { Text(L10n.t("\(state.scannedInstalledCount) 个", "\(state.scannedInstalledCount)")) } label: { Text(L10n.t("本次扫描识别", "Found in This Scan")) }
                    LabeledContent { Text(L10n.t("\(state.installedApps.count) 个", "\(state.installedApps.count)")) } label: { Text(L10n.t("已安装合计", "Total Installed")) }
                    Text(L10n.t("若有 App 未被识别为已安装，请把下方列表与缺失的 App 名称反馈给作者。", "If an app isn't detected as installed, please report the list below and the missing app's name to the author."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section(header: Text(L10n.t("路径诊断", "Path Diagnostics"))) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("App Group 路径", "App Group Path")).font(.headline)
                        Text(state.appGroupPath ?? L10n.t("未解析到（LCSharedUtils 不可用）", "Not resolved (LCSharedUtils unavailable)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    ForEach(state.scanLocations, id: \.path) { location in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(location.exists
                                 ? L10n.t("扫描到 \(location.count) 个", "Found \(location.count)")
                                 : L10n.t("目录不存在", "Folder doesn't exist"))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text(location.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                Section(header: Text(L10n.t("已识别的已安装 App", "Detected Installed Apps"))) {
                    if state.installedApps.isEmpty {
                        Text(L10n.t("未识别到任何已安装 App", "No installed apps detected"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(state.installedApps, id: \.bundlePath) { app in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.headline)
                            Text(versionLine(app))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(app.bundleIdentifier)
                                .font(.caption)
                                .textSelection(.enabled)
                            let aliases = app.allBundleIdentifiers
                                .filter { BundleID.normalized($0)
                                    != BundleID.normalized(app.bundleIdentifier) }
                            if !aliases.isEmpty {
                                Text(L10n.t("别名：\(aliases.joined(separator: ", "))", "Aliases: \(aliases.joined(separator: ", "))"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Text(app.bundlePath)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle(L10n.t("已安装识别诊断", "Installed Detection Diagnostics"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
        }
    }

    private func versionLine(_ app: InstalledApp) -> String {
        var parts: [String] = []
        if let version = app.version { parts.append(L10n.t("版本 \(version)", "Version \(version)")) }
        if let build = app.buildVersion { parts.append(L10n.t("构建 \(build)", "Build \(build)")) }
        return parts.isEmpty ? L10n.t("版本未知", "Unknown version") : parts.joined(separator: " · ")
    }
}


/// Self-managed source list: add by URL, swipe to delete.
struct ManageSourcesView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var newURL = ""
    @State private var errorMessage: String?
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(L10n.t("源 URL", "Source URL"), text: $newURL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                        Button(L10n.t("添加", "Add")) { add() }
                            .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                    Button(L10n.t("从 LC 原生源导入", "Import from LiveContainer Sources")) {
                        Task {
                            let added = await state.importNativeSources()
                            importMessage = added > 0
                                ? L10n.t("已导入 \(added) 个源", "Imported \(added) source(s)")
                                : L10n.t("没有新的源，已经是最新", "No new sources; already up to date")
                        }
                    }
                    if let importMessage {
                        Text(importMessage).foregroundStyle(.secondary).font(.footnote)
                    }
                }
                Section(L10n.t("我的源", "My Sources")) {
                    ForEach(state.managedSourceURLs, id: \.absoluteString) { url in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sourceName(for: url)).font(.body)
                                Text(url.absoluteString)
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !state.disabledSourceURLs.contains(url.absoluteString) },
                                set: { enabled in
                                    Task { await state.setSourceEnabled(url, enabled: enabled) }
                                }))
                                .labelsHidden()
                        }
                    }
                    .onDelete { offsets in
                        let urls = state.managedSourceURLs
                        for index in offsets {
                            Task { await state.removeManagedSource(urls[index]) }
                        }
                    }
                }
            }
            .navigationTitle(L10n.t("管理源", "Manage Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
        }
    }

    private func sourceName(for url: URL) -> String {
        if let index = state.sourceURLs.firstIndex(of: url),
           state.sourceNames.indices.contains(index) {
            return state.sourceNames[index]
        }
        return url.host ?? url.absoluteString
    }

    private func add() {
        let text = newURL.trimmingCharacters(in: .whitespaces)
        guard let url = LiveContainerDiscovery.parseSourceURLString(text),
              url.scheme == "http" || url.scheme == "https" else {
            errorMessage = L10n.t("URL 格式不对", "Invalid URL")
            return
        }
        if SourceURLNormalizer.contains(state.managedSourceURLs, url) {
            errorMessage = L10n.t("这个源已经添加过了", "This source is already added")
            return
        }
        errorMessage = nil
        newURL = ""
        Task { await state.addManualSource(url) }
    }
}


// MARK: - Local-only installed apps (not in any source)

enum LocalAppIcon {
    private static let cache = NSCache<NSString, UIImage>()
    static func image(bundlePath: String) -> UIImage? {
        if let hit = cache.object(forKey: bundlePath as NSString) { return hit }
        guard !bundlePath.isEmpty,
              let plist = NSDictionary(contentsOfFile: bundlePath + "/Info.plist")
        else { return nil }
        var names: [String] = []
        if let icons = plist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            names = files
        }
        if names.isEmpty, let file = plist["CFBundleIconFile"] as? String {
            names = [file]
        }
        // Prefer the largest variant present on disk.
        var best: UIImage?
        var bestArea: CGFloat = 0
        for name in names {
            for suffix in ["@3x.png", "@2x.png", ".png", ""] {
                let path = bundlePath + "/" + name + suffix
                if let image = UIImage(contentsOfFile: path) {
                    let area = image.size.width * image.size.height
                    if area > bestArea { best = image; bestArea = area }
                    break
                }
            }
        }
        if let best { cache.setObject(best, forKey: bundlePath as NSString) }
        return best
    }
}

struct LocalAppIconView: View {
    let app: InstalledApp
    var size: CGFloat = 64
    var body: some View {
        Group {
            if let image = LocalAppIcon.image(bundlePath: app.bundlePath) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "app").font(.title3).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .overlay(RoundedRectangle(cornerRadius: size * 0.22)
            .stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct LocalInstalledCard: View {
    let app: InstalledApp
    var onOpen: () -> Void
    private var versionText: String? {
        guard let version = app.version, !version.isEmpty else { return nil }
        if let build = app.buildVersion, !build.isEmpty, build != version {
            return "v\(version) (\(build))"
        }
        return "v\(version)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                LocalAppIconView(app: app, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text(app.bundleIdentifier)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let versionText {
                    Text(versionText)
                        .font(.caption).fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }
            Text(L10n.t("本地安装 · 未在源中", "Local install · Not in sources"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 2))
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }
}

struct LocalInstalledDetailView: View {
    let app: InstalledApp
    @State private var bundleSize: String?
    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    LocalAppIconView(app: app, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.title3).fontWeight(.semibold)
                        Text(L10n.t("本地安装 · 未在源中", "Local install · Not in sources"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                row(L10n.t("Bundle ID", "Bundle ID"), app.bundleIdentifier)
                if let version = app.version, !version.isEmpty {
                    row(L10n.t("版本", "Version"), version)
                }
                if let build = app.buildVersion, !build.isEmpty {
                    row(L10n.t("构建号", "Build"), build)
                }
                if let bundleSize {
                    row(L10n.t("应用包大小", "Bundle Size"), bundleSize)
                }
                if !app.bundlePath.isEmpty {
                    row(L10n.t("安装路径", "Bundle Path"), app.bundlePath)
                }
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let path = app.bundlePath
            bundleSize = await Task.detached(priority: .utility) {
                Self.formattedBundleSize(path: path)
            }.value
        }
    }
    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent { Text(value).multilineTextAlignment(.trailing) } label: { Text(title) }
    }
    private static func formattedBundleSize(path: String) -> String? {
        guard !path.isEmpty,
              let enumerator = FileManager.default.enumerator(atPath: path)
        else { return nil }
        var total: Int64 = 0
        for case let file as String in enumerator {
            let attrs = try? FileManager.default.attributesOfItem(
                atPath: path + "/" + file)
            total += (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard total > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
