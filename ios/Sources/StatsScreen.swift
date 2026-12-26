import SwiftUI

/// 統計。閲覧時間・開いた回数の多い画像の上位20件。最上位の「…」→「統計」から開く。
struct StatsScreen: View {
    enum Kind: String, CaseIterable, Identifiable {
        case time, count
        var id: String { rawValue }
        var label: String { self == .time ? "閲覧時間" : "開いた回数" }
    }

    @State private var kind: Kind = .time
    @State private var items: [Item] = []
    @State private var errorText: String?
    @State private var loaded = false
    @State private var viewer: ViewerTarget?
    @State private var openFolder: Folder?

    var body: some View {
        List {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                row(index, item)
                    .listRowBackground(Color.black)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 16))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .overlay {
            if let errorText {
                ContentUnavailableView("エラー", systemImage: "exclamationmark.triangle", description: Text(errorText))
            } else if loaded && items.isEmpty {
                ContentUnavailableView("まだ記録がありません", systemImage: "chart.bar",
                                       description: Text("拡大表示で見た画像が、ここに並びます"))
            } else if !loaded {
                ProgressView()
            }
        }
        .navigationTitle("統計")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("種類", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
        }
        .task(id: kind) { await load() }
        .refreshable { await load() }
        .fullScreenCover(item: $viewer, onDismiss: {
            // 見た分を送ってから並びを読み直す
            Task {
                await ViewStats.shared.flush()
                await load()
            }
        }) { target in
            PhotoViewer(items: items, start: target.index)
        }
        .navigationDestination(item: $openFolder) { FolderScreen(folder: $0) }
    }

    private func row(_ index: Int, _ item: Item) -> some View {
        HStack(spacing: 12) {
            Text("\(index + 1)")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(index < 3 ? Color.primary : Color.secondary)
                .frame(width: 36, alignment: .trailing)
            TileImage(imageId: item.imageId, side: 64, crop: Crop(item))
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.originalName ?? "名前なし")
                    .lineLimit(1)
                Text(item.folderName ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(kind == .time ? Self.duration(item.viewSeconds ?? 0) : "\(item.viewCount ?? 0) 回")
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                Text(kind == .time ? "\(item.viewCount ?? 0) 回" : Self.duration(item.viewSeconds ?? 0))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { viewer = ViewerTarget(index: index) }
        .contextMenu {
            if let fid = item.folderId {
                Button("「\(item.folderName ?? "")」を開く", systemImage: "folder") {
                    Task { await open(fid) }
                }
            }
        }
    }

    /// 1時間23分 / 5分12秒 / 42秒
    static func duration(_ seconds: Double) -> String {
        let t = Int(seconds.rounded())
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        if h > 0 { return "\(h)時間\(m)分" }
        if m > 0 { return "\(m)分\(s)秒" }
        return "\(s)秒"
    }

    private func load() async {
        do {
            errorText = nil
            let list = try await API.shared.ranking(kind: kind.rawValue)
            if list != items { items = list }
        } catch is CancellationError {
            return
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            errorText = error.localizedDescription
        }
        loaded = true
    }

    private func open(_ folderId: Int) async {
        do {
            openFolder = try await API.shared.folder(folderId)
        } catch {
            errorText = error.localizedDescription
        }
    }
}
