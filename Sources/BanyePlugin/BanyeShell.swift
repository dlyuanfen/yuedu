import SwiftUI
import UIKit
import GnoixPluginKit

enum BanyePaths {
    static var bundle: Bundle {
        // 资源以 folder 引用进 framework 的 BanyeResources 子目录
        if let url = Bundle(for: BanyePluginEntry.self).url(forResource: "BanyeResources", withExtension: nil),
           let b = Bundle(url: url) { return b }
        return Bundle(for: BanyePluginEntry.self)
    }
}

@objc(BanyePluginEntry)
@MainActor
public final class BanyePluginEntry: NSObject, GnoixPluginEntryPoint {
    @objc public static func register() { BanyeModuleRegistrar.registerModule() }
}

@MainActor
public final class BanyeModule: GnoixModule {
    public static var descriptor: GnoixModuleDescriptor {
        GnoixModuleDescriptor(id: "banye", title: "阅读", iconSystemName: "book.fill", order: 51, version: "1.6.12")
    }
    public static var capabilities: Set<GnoixCapability> { [.backgroundAudio, .largeCache] }
    private var context: GnoixModuleContext?
    public init() {}
    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        self.context = context
        return AnyView(BanyeRootView()
            .environmentObject(BookSourceRepository.shared)
            .environmentObject(BookshelfRepository.shared)
            .environmentObject(DownloadManager.shared)
            .tint(DS.accent))
    }
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        AnyView(SettingsView()
            .environmentObject(BookSourceRepository.shared)
            .environmentObject(BookshelfRepository.shared)
            .environmentObject(DownloadManager.shared))
    }
    public func moduleDidActivate() {}
    public func moduleDidDeactivate() { BanyeTTS.shared.stop() }
    public func moduleWillUnload() { context = nil }
}

enum BanyePage: Int { case shelf, discover, mine }

/// 阅读页底栏显隐的内存状态。不用 @AppStorage：UserDefaults 写入 + 跨视图失效
/// 会在进出阅读转场中途触发整树重绘，是香色昨晚卡顿/底栏抖动的同类问题。
@MainActor
final class BanyeChromeState: ObservableObject {
    static let shared = BanyeChromeState()
    @Published var isReading = false
    /// 右上角菜单「本地导入」触发书架文件选择器（计数变化即触发）
    @Published var importRequest = 0
    /// 书籍详情页打开计数：>0 时隐藏壳顶部导航（详情页全屏、只留自带二级栏）。
    /// 用计数不用 Bool：阅读页里再开详情时，底层详情 onDisappear 不会误恢复顶栏。
    @Published var detailOpenCount = 0
    /// 书架列表模式（false=网格，true=列表），右上角四格图标切换
    @Published var shelfListMode = false
    private init() {}
    func setReading(_ value: Bool) {
        guard isReading != value else { return }
        var tx = Transaction(); tx.animation = nil
        withTransaction(tx) { isReading = value }
    }
}

struct BanyeRootView: View {
    @State private var page: BanyePage = .shelf
    @State private var visited: Set<BanyePage> = [.shelf]
    @State private var pendingSearch: String?
    @State private var showSearch = false
    @State private var showSources = false
    @ObservedObject private var chrome = BanyeChromeState.shared

    var body: some View {
        ZStack {
            pageView(.shelf) {
                BookshelfView(
                    onDiscover: { page = .discover },
                    onSearch: { showSearch = true },
                    onSources: { showSources = true },
                    onMine: { page = .mine }
                )
            }
            pageView(.discover) {
                DiscoverView { keyword in pendingSearch = keyword; showSearch = true }
            }
            pageView(.mine) {
                SettingsView(embedded: true)
            }
        }
        .background(Color(light: .white, dark: .black).ignoresSafeArea())
        // 底部悬浮毛玻璃胶囊标签栏（效果图）：书架 / 发现 / 我的，无听书
        .overlay(alignment: .bottom) {
            if chrome.detailOpenCount == 0 {
                bottomTabBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }
        }
        // 搜索向上弹出 sheet，下拉关闭，不做整页跳转
        .sheet(isPresented: $showSearch) {
            SearchView(pendingKeyword: $pendingSearch, onBack: { showSearch = false })
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        // 书源和搜索一样向上弹出 sheet、下拉关闭
        .sheet(isPresented: $showSources) {
            BookSourceView()
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .environmentObject(chrome)
        .onAppear {
            chrome.setReading(false)
            GitHubBackupManager.shared.startAutoCheck(
                shelf: BookshelfRepository.shared, sourceRepo: BookSourceRepository.shared)
        }
        .onChange(of: page) { _, newPage in visited.insert(newPage) }
    }

    @ViewBuilder
    private func pageView<Content: View>(_ p: BanyePage, @ViewBuilder content: () -> Content) -> some View {
        // 只挂载访问过的页面，访问过后保持挂载，保住各页状态。
        if visited.contains(p) {
            content()
                .opacity(page == p ? 1 : 0)
                .allowsHitTesting(page == p)
                .accessibilityHidden(page != p)
        }
    }

    private var bottomTabBar: some View {
        HStack(spacing: 4) {
            tabButton("书架", icon: "books.vertical.fill", .shelf)
            tabButton("发现", icon: "safari", .discover)
            tabButton("我的", icon: "person.fill", .mine)
        }
        .padding(6)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous)
                    .fill(Color(light: .white, dark: .black).opacity(0.35)))
                .overlay(Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.14), radius: 18, x: 0, y: 6)
        }
    }

    private func tabButton(_ title: String, icon: String, _ p: BanyePage) -> some View {
        let selected = page == p
        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { page = p }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.blue : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background {
                if selected {
                    Capsule(style: .continuous)
                        .fill(Color.blue.opacity(0.13))
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
