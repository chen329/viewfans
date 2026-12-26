import SwiftUI

/// お気に入りに入れた画像を、入れた日時の新しい順に並べる画面。最上位の「お気に入り」のマスから開く。
struct FavoritesScreen: View {
    /// 列数の保存先(フォルダの ID と重ならない値)
    private static let columnKey = -1

    @State private var items: [Item] = []
    @State private var errorText: String?
    @State private var loaded = false

    @State private var columns = 5
    @State private var landscape = false
    @State private var pinchBase: Int?
    @State private var showColumns = false

    @State private var viewer: ViewerTarget?
    @State private var cropTarget: Item?
    @State private var openFolder: Folder?
    @State private var selecting = false
    @State private var selected: Set<Int> = []
    /// 拡大表示の中で外したものは、閉じたときに一覧から消す
    @State private var dirty = false
    @State private var showSlideshow = false
    @State private var saveState: PhotoSaver.State?

    var body: some View {
        GeometryReader { geo in
            let side = max(1, (geo.size.width - CGFloat(columns - 1)) / CGFloat(columns))
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: columns), spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        tile(index, item, side: side)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
            }
            .simultaneousGesture(pinch)
            .overlay {
                if let errorText {
                    ContentUnavailableView("エラー", systemImage: "exclamationmark.triangle", description: Text(errorText))
                } else if loaded && items.isEmpty {
                    ContentUnavailableView("お気に入りはありません", systemImage: "heart",
                                           description: Text("画像の長押しか拡大表示のハートで追加できます"))
                } else if !loaded {
                    ProgressView()
                }
            }
            .onAppear { updateOrientation(geo.size) }
            .onChange(of: geo.size) { _, size in updateOrientation(size) }
        }
        .background(Color.black)
        .navigationTitle(selecting ? "\(selected.count) 枚を選択" : "お気に入り")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(selecting)
        .toolbar { toolbarContent }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: columns) { _, value in
            ColumnStore.set(value, folder: Self.columnKey, landscape: landscape)
        }
        .fullScreenCover(item: $viewer, onDismiss: {
            if dirty { dirty = false; Task { await load() } }
        }) { target in
            PhotoViewer(items: items, start: target.index, onFavorite: { _, _ in dirty = true }, onRotation: { item, deg in
                if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].rotation = deg }
            })
        }
        .overlay(alignment: .bottom) { SaveToast(state: saveState) }
        .slideshow(isPresented: $showSlideshow, items: items, onRotation: { item, deg in
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].rotation = deg }
        })
        .sheet(item: $cropTarget) { item in
            NavigationStack {
                CropEditor(imageId: item.imageId, crop: Crop(item)) { crop in
                    try await API.shared.patchItem(item.id, crop: crop)
                } onSaved: { crop in
                    if let i = items.firstIndex(where: { $0.id == item.id }) {
                        items[i].cropX = crop.x
                        items[i].cropY = crop.y
                        items[i].cropZoom = crop.zoom
                    }
                }
            }
        }
        .navigationDestination(item: $openFolder) { FolderScreen(folder: $0) }
    }

    // MARK: - ツールバー

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("完了") { selecting = false; selected = [] }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(selected.count == items.count ? "選択解除" : "すべて選択") {
                    selected = selected.count == items.count ? [] : Set(items.map(\.id))
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                Button("お気に入りから外す", systemImage: "heart.slash") {
                    Task { await unfavorite(Array(selected)) }
                }
                .disabled(selected.isEmpty)
                Spacer()
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("列数を変更", systemImage: "square.grid.3x3") { showColumns = true }
                    if !items.isEmpty {
                        Button("選択", systemImage: "checkmark.circle") { selecting = true }
                        Button("スライドショー", systemImage: "play.rectangle") { showSlideshow = true }
                    }
                    Button("再読み込み", systemImage: "arrow.clockwise") { Task { await load() } }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .popover(isPresented: $showColumns) {
                    ColumnPicker(columns: $columns)
                        .presentationCompactAdaptation(.popover)
                }
            }
        }
    }

    // MARK: - マス

    @ViewBuilder
    private func tile(_ index: Int, _ item: Item, side: CGFloat) -> some View {
        let image = TileImage(imageId: item.imageId, side: side, crop: Crop(item))
        if selecting {
            image
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: max(14, min(side * 0.15, 28))))
                        .foregroundStyle(.white, selected.contains(item.id) ? Color.accentColor : Color.black.opacity(0.3))
                        .padding(4)
                }
                .overlay {
                    if selected.contains(item.id) { Color.white.opacity(0.15) }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                }
        } else {
            image
                .contentShape(Rectangle())
                .onTapGesture { viewer = ViewerTarget(index: index) }
                .contextMenu {
                    Button("お気に入りから外す", systemImage: "heart.slash") { Task { await unfavorite([item.id]) } }
                    if let fid = item.folderId {
                        Button("「\(item.folderName ?? "")」を開く", systemImage: "folder") {
                            Task { await open(fid) }
                        }
                    }
                    Button("写真に保存", systemImage: "square.and.arrow.down") {
                        saveState = .saving
                        Task {
                            saveState = await PhotoSaver.save([item])
                            try? await Task.sleep(for: .seconds(2))
                            saveState = nil
                        }
                    }
                    Button("表示位置を調整", systemImage: "crop") { cropTarget = item }
                }
        }
    }

    // MARK: - 列数

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = pinchBase ?? columns
                if pinchBase == nil { pinchBase = base }
                let steps = Int((log(value.magnification) / log(1.3)).rounded())
                let target = min(max(base - steps, ColumnStore.range.lowerBound), ColumnStore.range.upperBound)
                if target != columns {
                    withAnimation(.easeInOut(duration: 0.15)) { columns = target }
                }
            }
            .onEnded { _ in pinchBase = nil }
    }

    private func updateOrientation(_ size: CGSize) {
        let isLandscape = size.width > size.height
        if isLandscape != landscape || !loaded {
            landscape = isLandscape
            columns = ColumnStore.get(folder: Self.columnKey, landscape: isLandscape)
        }
    }

    // MARK: - 読み込み・操作

    private func load() async {
        do {
            errorText = nil
            var all: [Item] = []
            var offset = 0
            while true {
                let page = try await API.shared.favorites(offset: offset, limit: 1000)
                all += page.items
                offset += page.items.count
                if page.items.isEmpty || offset >= page.total { break }
            }
            if all != items { items = all }
            selected.formIntersection(Set(all.map(\.id)))
        } catch is CancellationError {
            return
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            errorText = error.localizedDescription
        }
        loaded = true
    }

    private func unfavorite(_ ids: [Int]) async {
        do {
            try await API.shared.setFavorite(ids, false)
            let gone = Set(ids)
            withAnimation(.easeInOut(duration: 0.2)) { items.removeAll { gone.contains($0.id) } }
            selected.subtract(gone)
            if selected.isEmpty { selecting = false }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func open(_ folderId: Int) async {
        do {
            openFolder = try await API.shared.folder(folderId)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 最上位の最後(「最近削除した項目」の前)に置く「お気に入り」のマス。
struct FavoritesTile: View {
    let count: Int
    let side: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(white: 0.12)
            Image(systemName: "heart")
                .font(.system(size: max(14, side * 0.25)))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if side >= 64 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("お気に入り").font(.system(size: min(max(side * 0.075, 10), 20), weight: .semibold)).lineLimit(1)
                    Text("\(count) 枚").font(.system(size: min(max(side * 0.06, 9), 16))).foregroundStyle(.secondary)
                }
                .padding(max(4, side * 0.06))
            }
        }
    }
}
