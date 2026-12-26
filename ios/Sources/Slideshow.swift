import SwiftUI
import UIKit

/// スライドショーの順番。
enum SlideshowOrder: String, CaseIterable, Identifiable {
    /// フォルダの表示順(手動の並び順を含む)
    case ascending
    /// 表示順の逆
    case descending
    /// 開始時にシャッフルし、一巡するまで同じ画像を出さない
    case random

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ascending: return "昇順"
        case .descending: return "降順"
        case .random: return "ランダム"
        }
    }
}

/// スライドショーの設定。端末に保存し、次回の既定値にする。
enum SlideshowSettings {
    static let intervalRange: ClosedRange<Double> = 1...60

    static var interval: Double {
        get {
            let v = UserDefaults.standard.double(forKey: "slideshow.interval")
            return v == 0 ? 5 : min(max(v, intervalRange.lowerBound), intervalRange.upperBound)
        }
        set { UserDefaults.standard.set(newValue, forKey: "slideshow.interval") }
    }

    static var order: SlideshowOrder {
        get { SlideshowOrder(rawValue: UserDefaults.standard.string(forKey: "slideshow.order") ?? "") ?? .ascending }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "slideshow.order") }
    }
}

/// 開始前の設定シート。
struct SlideshowSetupView: View {
    let count: Int
    let onStart: () -> Void

    @State private var interval = SlideshowSettings.interval
    @State private var order = SlideshowSettings.order
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                HStack {
                    Slider(value: $interval, in: SlideshowSettings.intervalRange, step: 1)
                    Text("\(Int(interval)) 秒")
                        .monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }
            } header: {
                Text("1枚あたりの時間")
            }
            Section {
                Picker("順番", selection: $order) {
                    ForEach(SlideshowOrder.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("順番")
            } footer: {
                Text("\(count) 枚。昇順はフォルダの並び順です。")
            }
        }
        .navigationTitle("スライドショー")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("開始") {
                    SlideshowSettings.interval = interval
                    SlideshowSettings.order = order
                    onStart()
                    dismiss()
                }
            }
        }
    }
}

struct SlideshowRequest: Identifiable {
    let id = UUID()
    /// 最初に出す画像の番号(nil なら順番の先頭から)
    let start: Int?
}

extension View {
    /// 設定シート → 全画面のスライドショーの流れを付ける。
    /// start: 開始する画像の番号(nil なら順番の先頭から)。onClose: 最後に表示していた画像の番号。
    /// onPlaying: 全画面のスライドショーを出したとき true、閉じたとき false。
    /// onRotation: スライドショーの中で回転を保存したとき(一覧の値を合わせるため)。
    func slideshow(isPresented: Binding<Bool>, items: [Item], start: @escaping () -> Int? = { nil },
                   onPlaying: ((Bool) -> Void)? = nil, onClose: ((Int) -> Void)? = nil,
                   onRotation: ((Item, Double) -> Void)? = nil) -> some View {
        modifier(SlideshowLauncher(isPresented: isPresented, items: items, start: start,
                                   onPlaying: onPlaying, onClose: onClose, onRotation: onRotation))
    }
}

struct SlideshowLauncher: ViewModifier {
    @Binding var isPresented: Bool
    let items: [Item]
    let start: () -> Int?
    let onPlaying: ((Bool) -> Void)?
    let onClose: ((Int) -> Void)?
    let onRotation: ((Item, Double) -> Void)?

    @State private var startRequested = false
    @State private var playing: SlideshowRequest?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: {
                // シートが閉じきってから全画面を出す(同時に出すと表示に失敗する)
                if startRequested {
                    startRequested = false
                    playing = SlideshowRequest(start: start())
                }
            }) {
                NavigationStack {
                    SlideshowSetupView(count: items.count) { startRequested = true }
                }
                .presentationDetents([.medium])
            }
            .fullScreenCover(item: $playing) { req in
                SlideshowView(items: items, start: req.start, interval: SlideshowSettings.interval,
                              mode: SlideshowSettings.order, onClose: onClose, onRotation: onRotation)
            }
            .onChange(of: playing != nil) { _, on in onPlaying?(on) }
    }
}

/// 全画面のスライドショー。タップで一時停止・再開(止めている間は操作ボタンを表示)、
/// 左右スワイプで前後(タイマーはそこからやり直し)、下スワイプで閉じる。切り替えはクロスフェード。
/// 画像は保存されている回転で表示し、2本指のひねりで回転を変えて保存できる(回している間はタイマーを止める)。
struct SlideshowView: View {
    let items: [Item]
    let interval: Double
    let mode: SlideshowOrder
    let onClose: ((Int) -> Void)?
    let onRotation: ((Item, Double) -> Void)?

    /// 表示する順番(items の番号)
    @State private var order: [Int]
    @State private var pos = 0
    /// 切り替えのたびに増やす。クロスフェードとタイマーのやり直しに使う
    @State private var step = 0
    @State private var images: [Int: UIImage] = [:]
    @State private var full: Set<Int> = []
    @State private var paused = false
    /// 画像ごとの回転(度)と、ひねっている最中の角度
    @State private var rotations: [Int: Double]
    @State private var twist: Double?
    @State private var lock = AppLock.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    init(items: [Item], start: Int?, interval: Double, mode: SlideshowOrder, onClose: ((Int) -> Void)?,
         onRotation: ((Item, Double) -> Void)? = nil) {
        self.items = items
        self.interval = interval
        self.mode = mode
        self.onClose = onClose
        self.onRotation = onRotation
        _rotations = State(initialValue: Dictionary(items.map { ($0.id, $0.rotation ?? 0) }, uniquingKeysWith: { a, _ in a }))
        _order = State(initialValue: Self.makeOrder(count: items.count, start: start, mode: mode))
    }

    static func makeOrder(count: Int, start: Int?, mode: SlideshowOrder) -> [Int] {
        let all = Array(0..<count)
        switch mode {
        case .ascending:
            guard let s = start, all.indices.contains(s) else { return all }
            return Array(all[s...] + all[..<s])
        case .descending:
            let rev = Array(all.reversed())
            guard let s = start, let k = rev.firstIndex(of: s) else { return rev }
            return Array(rev[k...] + rev[..<k])
        case .random:
            var r = all.shuffled()
            if let s = start, let k = r.firstIndex(of: s) { r.swapAt(0, k) }
            return r
        }
    }

    private var current: Int? { order.indices.contains(pos) ? order[pos] : nil }

    /// 次に出す画像(順番と位置)。ランダムで一巡したら並べ直す(直前と同じ画像から始めない)
    private func nextState() -> (order: [Int], pos: Int) {
        if pos + 1 < order.count { return (order, pos + 1) }
        guard mode == .random, order.count > 1 else { return (order, 0) }
        var r = order.shuffled()
        if r.first == order.last { r.swapAt(0, r.count - 1) }
        return (r, 0)
    }

    private var running: Bool {
        !paused && twist == nil && !lock.locked && phase == .active && order.count > 1
    }

    private func rotation(of index: Int) -> Double {
        guard items.indices.contains(index) else { return 0 }
        return rotations[items[index].id] ?? 0
    }

    /// 0・90・180・270度から5度以内なら、その角度に合わせる。0〜360に収める。
    static func normalize(_ deg: Double) -> Double {
        let near = (deg / 90).rounded() * 90
        var d = abs(deg - near) < 5 ? near : deg
        d = d.truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d >= 359.995 ? 0 : (d * 100).rounded() / 100
    }

    private var twistGesture: some Gesture {
        RotateGesture()
            .onChanged { v in
                guard let c = current else { return }
                twist = Self.normalize(rotation(of: c) + v.rotation.degrees)
            }
            .onEnded { v in
                guard let c = current else { twist = nil; return }
                let deg = Self.normalize(rotation(of: c) + v.rotation.degrees)
                twist = nil
                let item = items[c]
                if deg != rotation(of: c) {
                    rotations[item.id] = deg
                    onRotation?(item, deg)
                    Task { try? await API.shared.patchItemRotation(item.id, degrees: deg) }
                }
            }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let c = current, let img = images[c] {
                SlideImage(image: img, degrees: twist ?? rotation(of: c))
                    .id(step)
                    .transition(.opacity)
            } else {
                ProgressView()
            }
            if paused { chrome }
            if let twist {
                VStack {
                    Text("\(Int(twist.rounded()))°")
                        .font(.headline.monospacedDigit())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 80)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) { paused.toggle() }
        }
        .simultaneousGesture(twistGesture)
        .gesture(
            DragGesture(minimumDistance: 30)
                .onEnded { v in
                    let dx = v.translation.width, dy = v.translation.height
                    if twist != nil { return }
                    if abs(dx) > abs(dy), abs(dx) > 50 {
                        move(dx < 0 ? 1 : -1)
                    } else if dy > 80, dy > abs(dx) {
                        close()
                    }
                }
        )
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: lock.locked) { _, locked in
            if locked { paused = true }
        }
        // 表示中の画像を読み込み、続けて次の画像を先読みする
        .task(id: step) {
            guard let c = current else { return }
            await load(c)
            let n = nextState()
            if n.order.indices.contains(n.pos) { await load(n.order[n.pos]) }
            trim()
        }
        // タイマー。止めたとき・切り替えたときはやり直す
        .task(id: "\(step)-\(running)") {
            guard running else { return }
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, running else { return }
            let n = nextState()
            guard n.order.indices.contains(n.pos) else { return }
            // 次の画像の読み込みが終わるまで進まない
            await load(n.order[n.pos])
            guard !Task.isCancelled, running else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                order = n.order
                pos = n.pos
                step += 1
            }
        }
    }

    private var chrome: some View {
        VStack {
            HStack {
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .font(.title3)
                        .padding(12)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .tint(.white)
                Spacer()
                Text("\(pos + 1) / \(order.count)")
                    .font(.footnote)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding()
            Spacer()
            HStack(spacing: 40) {
                Button { move(-1) } label: { Image(systemName: "backward.fill") }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { paused = false }
                } label: {
                    Image(systemName: "play.fill").font(.largeTitle)
                }
                Button { move(1) } label: { Image(systemName: "forward.fill") }
            }
            .font(.title2)
            .tint(.white)
            .padding(.horizontal, 32)
            .padding(.vertical, 16)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 40)
        }
        .transition(.opacity)
    }

    private func move(_ d: Int) {
        guard !order.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            if d > 0 {
                let n = nextState()
                order = n.order
                pos = n.pos
            } else {
                pos = (pos - 1 + order.count) % order.count
            }
            step += 1
        }
    }

    private func close() {
        if let c = current { onClose?(c) }
        dismiss()
    }

    /// 中間サイズ → 元画像の順に読み込む。
    private func load(_ index: Int) async {
        guard items.indices.contains(index), !full.contains(index) else { return }
        let item = items[index]
        if images[index] == nil,
           let m = await ImageStore.shared.image(id: item.imageId, variant: .medium, maxPixel: 1600) {
            images[index] = m
        }
        if Task.isCancelled { return }
        if let o = await ImageStore.shared.image(id: item.imageId, variant: .original, maxPixel: 4096) {
            images[index] = o
            full.insert(index)
        }
    }

    /// メモリ節約のため、前・今・次の画像だけを残す。
    private func trim() {
        guard !order.isEmpty else { return }
        var keep: Set<Int> = [order[pos], order[(pos - 1 + order.count) % order.count]]
        let n = nextState()
        if n.order.indices.contains(n.pos) { keep.insert(n.order[n.pos]) }
        for k in images.keys where !keep.contains(k) {
            images[k] = nil
            full.remove(k)
        }
    }
}

/// 1枚分の表示。切り替えのとき、消える側が元の画像を持ったままフェードするように値で受け取る。
/// 回転したときは、回した外接の大きさが画面に収まるように縮める。
private struct SlideImage: View {
    let image: UIImage
    let degrees: Double

    var body: some View {
        GeometryReader { geo in
            let w = image.size.width, h = image.size.height
            let r = CGFloat(degrees * .pi / 180)
            let bw = w * abs(cos(r)) + h * abs(sin(r))
            let bh = w * abs(sin(r)) + h * abs(cos(r))
            let fit = (w > 0 && h > 0) ? min(geo.size.width / bw, geo.size.height / bh) : 1
            Image(uiImage: image)
                .resizable()
                .frame(width: w * fit, height: h * fit)
                .rotationEffect(.degrees(degrees))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .ignoresSafeArea()
    }
}
