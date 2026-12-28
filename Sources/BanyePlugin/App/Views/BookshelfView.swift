import SwiftUI
import UniformTypeIdentifiers

/// 书架页：白色背景、无筛选行、无底部继续阅读；三列封面网格，
/// 封面左下已读%/未读，书名在下。本地导入由右上角菜单触发。
struct BookshelfView: View {
    @EnvironmentObject private var shelf: BookshelfRepository
    @EnvironmentObject private var sourceRepo: BookSourceRepository
    @EnvironmentObject private var downloader: DownloadManager

    var onDiscover: () -> Void = {}
    var onSearch: () -> Void = {}
    var onSources: () -> Void = {}
    var onMine: () -> Void = {}
    @State private var filter: ShelfFilter = .all
    @State private var isEditing = false
    @ObservedObject private var chrome = BanyeChromeState.shared
    @State private var selectedBook: Book?
    @State private var reading: ShelfReading?
    @State private var isOpening = false
    @State private var toast: String?
    @State private var showImporter = false
    /// 书籍更新检测：上次检测时间，1 小时检测一次（1.6.3）
    @AppStorage("shelf.lastUpdateCheck") private var lastUpdateCheck: Double = 0
    @State private var checkingUpdates = false
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Group {
                    if filteredBooks.isEmpty {
                        emptyContent
                    } else if chrome.shelfListMode {
                        listContent
                    } else {
                        gridContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(AppBackground())
            .navigationBarHidden(true)
            .fullScreenCover(item: $reading) { target in
                ReaderHostView(book: target.book, chapters: target.chapters,
                               startIndex: target.index, startPosition: target.position) { _, _ in }
                    .environmentObject(BookSourceRepository.shared)
                    .environmentObject(BookshelfRepository.shared)
                    .environmentObject(DownloadManager.shared)
            }
            .fullScreenCover(item: $selectedBook) { book in
                BookDetailView(book: book)
                    .environmentObject(BookSourceRepository.shared)
                    .environmentObject(BookshelfRepository.shared)
                    .environmentObject(DownloadManager.shared)
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.plainText, .epub, .data],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .overlay(alignment: .top) {
                if isImporting || isOpening {
                    ProgressView(isOpening ? "正在打开…" : "正在导入…")
                        .padding(12)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                }
            }
            .toast($toast)
            .onChange(of: chrome.importRequest) { _, _ in showImporter = true }
            .task {
                // 打开书架先看是否到期，之后应用打开期间每分钟醒一次，
                // 到 1 小时就检测一轮有无新章节
                while !Task.isCancelled {
                    if Date().timeIntervalSince1970 - lastUpdateCheck >= 3600 {
                        await checkBookUpdates()
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                }
            }
        }
    }

    private var emptyContent: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.blue)
            Text(shelf.books.isEmpty ? "书架空空如也" : "这一类还没有书")
                .font(.system(size: 20, weight: .semibold))
            Text("在「发现」中探索书源分类与热门好书，\n或一键导入本地 TXT / EPUB 书籍畅读")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button { onDiscover() } label: {
                    Label("前往发现", systemImage: "sparkles")
                        .font(.system(size: 15, weight: .medium))
                        .padding(.horizontal, 18).frame(height: 44)
                        .background(Capsule().fill(Color.blue))
                        .foregroundStyle(.white)
                }
                Button { showImporter = true } label: {
                    Label("导入本地", systemImage: "square.and.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .padding(.horizontal, 18).frame(height: 44)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.top, 6)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gridContent: some View {
        GeometryReader { geo in
            // 1.6.1：一排最多 3 本，封面只比四列时大一点点（上限 96），
            // 剩余宽度全部分给间距，一排尺寸与间距平均分，不挤在一起
            let spacing: CGFloat = 18
            let width = (geo.size.width - 40 - spacing * 2) / 3
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: 3),
                          spacing: 24) {
                    ForEach(filteredBooks) { item in
                        Button { tapBook(item) } label: {
                            gridCell(item, width: width)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { contextMenu(for: item) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 110)
            }
        }
    }

    private var listContent: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(filteredBooks) { item in
                    Button { tapBook(item) } label: {
                        HStack(spacing: 14) {
                            BookCover(url: item.book.displayCover, width: 52, height: 73,
                                      fallbackText: item.book.name)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .shadow(color: .black.opacity(0.14), radius: 6, x: 0, y: 3)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.book.name).font(.system(size: 17))
                                    .foregroundStyle(.primary).lineLimit(1)
                                progressBar(item.progress, width: 150)
                                Text(progressText(item))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.hasUpdate {
                                Circle().fill(Color.red).frame(width: 10, height: 10)
                            }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { contextMenu(for: item) }
                    Divider().padding(.leading, 82)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 110)
        }
    }

    private func gridCell(_ item: ShelfBook, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                BookCover(url: item.book.displayCover, width: width, height: width * 1.28,
                          fallbackText: item.book.name)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 9, x: 0, y: 4)
                if item.hasUpdate {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .padding(7)
                        .frame(width: width, alignment: .topTrailing)
                }
                if isEditing {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.white, Color.red)
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                        .padding(6)
                }
            }
            .frame(width: width, height: width * 1.28)
            Text(item.book.name)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
            progressBar(item.progress, width: width)
            HStack(spacing: 2) {
                Text("读至").foregroundStyle(.secondary)
                Text("\(Int((item.progress * 100).rounded()))%")
                    .foregroundStyle(Color.blue)
            }
            .font(.system(size: 13))
            .frame(width: width, alignment: .leading)
        }
    }

    private func progressBar(_ progress: Double, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.10))
            Capsule().fill(Color.blue)
                .frame(width: max(0, min(1, progress)) * width)
        }
        .frame(width: width, height: 4)
    }

    private func progressText(_ item: ShelfBook) -> String {
        item.progress > 0 ? "读至 \(Int((item.progress * 100).rounded()))%" : "未读"
    }

    private func tapBook(_ item: ShelfBook) {
        if isEditing {
            withAnimation { shelf.remove(item.book.bookUrl) }
            toast = "已从书架移除"
        } else {
            openReading(item.book)
        }
    }

    // MARK: - 效果图头部：大标题 / 搜索条 / 筛选段 / 编辑

    private enum ShelfFilter: String, CaseIterable {
        case all = "全部", reading = "在读", finished = "已读完"
    }

    private var filteredBooks: [ShelfBook] {
        switch filter {
        case .all: return shelf.books
        case .reading: return shelf.books.filter { $0.progress > 0 && $0.progress < 0.995 }
        case .finished: return shelf.books.filter { $0.progress >= 0.995 }
        }
    }

    private var readingCount: Int {
        shelf.books.filter { $0.progress > 0 && $0.progress < 0.995 }.count
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("书架")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("共 \(shelf.books.count) 本 · \(readingCount) 本在读")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // 排版切换（网格 / 列表），不是加号
                circleButton(chrome.shelfListMode ? "square.grid.2x2" : "list.bullet",
                             label: chrome.shelfListMode ? "切换为网格排版" : "切换为列表排版") {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        chrome.shelfListMode.toggle()
                    }
                }
                Menu {
                    Button { onSources() } label: { Label("书源管理", systemImage: "square.stack.3d.up") }
                    Button { showImporter = true } label: { Label("本地导入 TXT/EPUB", systemImage: "square.and.arrow.down") }
                    Button { onMine() } label: { Label("设置", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .background(glassCircle)
                }
                .accessibilityLabel("更多选项")
            }

            // 搜索条：点开搜索弹出页，下拉关闭；右侧调节图标进书源管理
            HStack(spacing: 10) {
                Button { onSearch() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("搜索书名、作者")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索书名、作者")
                Button { onSources() } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 38, height: 38)
                        .background(glassCircle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("书源管理")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 52)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(light: .white, dark: .black).opacity(0.45)))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.06), radius: 10, y: 3)
            }

            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    ForEach(ShelfFilter.allCases, id: \.self) { item in
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) { filter = item }
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 16, weight: filter == item ? .semibold : .regular))
                                .foregroundStyle(filter == item ? Color.primary : Color.secondary)
                                .padding(.horizontal, 18)
                                .frame(height: 38)
                                .background {
                                    if filter == item {
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(Color(light: .white, dark: Color(white: 0.22)))
                                            .shadow(color: Color.black.opacity(0.10), radius: 5, y: 2)
                                    }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                }
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) { isEditing.toggle() }
                } label: {
                    Text(isEditing ? "完成" : "编辑")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.blue)
                }
                .buttonStyle(.plain)
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        chrome.shelfListMode.toggle()
                    }
                } label: {
                    Image(systemName: chrome.shelfListMode ? "square.grid.2x2" : "list.bullet")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.blue)
                        .frame(width: 44, height: 44)
                        .background {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(chrome.shelfListMode ? "切换为网格排版" : "切换为列表排版")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(Color(light: .white, dark: .black))
    }

    private var glassCircle: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .overlay(Circle().fill(Color(light: .white, dark: .black).opacity(0.45)))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(0.08), radius: 9, y: 3)
    }

    private func circleButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 48, height: 48)
                .background(glassCircle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func contextMenu(for item: ShelfBook) -> some View {
        Button { selectedBook = item.book } label: { Label("查看详情", systemImage: "info.circle") }
        if item.hasUpdate {
            Button { shelf.markUpdateSeen(bookUrl: item.book.bookUrl) } label: {
                Label("标记已读", systemImage: "checkmark.circle")
            }
        }
        Button(role: .destructive) {
            withAnimation { shelf.remove(item.book.bookUrl) }
            toast = "已从书架移除"
        } label: { Label("移出书架", systemImage: "trash") }
    }

    /// 书籍更新检测：逐本拉最新目录比章节数，有新章节的书封面右下角红点。
    /// 本地书/找不到书源的跳过；单本失败不影响其他书。
    private func checkBookUpdates() async {
        guard !checkingUpdates, !shelf.books.isEmpty else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        lastUpdateCheck = Date().timeIntervalSince1970
        let targets: [(Book, BookSource)] = shelf.books.compactMap { item in
            guard item.book.canUpdate,
                  let source = sourceRepo.source(for: item.book.origin) else { return nil }
            return (item.book, source)
        }
        guard !targets.isEmpty else { return }
        // 每批 4 本并发，避免书多时串行太久、也避免一口气打爆书源
        var index = 0
        while index < targets.count {
            let batch = Array(targets[index..<min(index + 4, targets.count)])
            index += batch.count
            await withTaskGroup(of: (String, [BookChapter])?.self) { group in
                for (book, source) in batch {
                    group.addTask {
                        guard let chapters = try? await WebBook.chapterList(source: source, book: book),
                              !chapters.isEmpty else { return nil }
                        return (book.bookUrl, chapters)
                    }
                }
                for await result in group {
                    if let (bookUrl, chapters) = result {
                        shelf.applyUpdateCheck(bookUrl: bookUrl, chapters: chapters)
                    }
                }
            }
        }
    }

    /// 书架点书直接进阅读（续上次进度），详情从阅读页右上角菜单进。
    private func openReading(_ book: Book) {
        guard !isOpening else { return }
        isOpening = true
        Task {
            defer { isOpening = false }
            var detail = book
            var chapters = shelf.loadChapters(for: book.bookUrl)
            if chapters.isEmpty {
                guard let source = sourceRepo.source(for: book.origin) else {
                    // 1.5.26：目录失败也能点进去，详情页提示换源，不只弹提示
                    selectedBook = detail
                    return
                }
                do {
                    detail = try await WebBook.bookInfo(source: source, book: detail)
                    chapters = try await WebBook.chapterList(source: source, book: detail)
                } catch {
                    selectedBook = detail
                    return
                }
            }
            guard let position = shelf.beginReading(book: detail, chapters: chapters) else {
                selectedBook = detail
                return
            }
            reading = ShelfReading(book: detail, chapters: chapters,
                                   index: position.chapter, position: position.offset)
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let name = try await LocalBookImporter.importBook(from: url, shelf: shelf)
                toast = "已导入《\(name)》"
            } catch {
                toast = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}


/// 书架直达阅读目标，用于 fullScreenCover(item:)
private struct ShelfReading: Identifiable {
    let book: Book
    let chapters: [BookChapter]
    let index: Int
    let position: Int
    var id: String { book.bookUrl }
}
