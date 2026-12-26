import SwiftUI
import UIKit

/// 全画面の拡大表示。左右で前後、ダブルタップで拡大(回転・拡大しているときは元に戻す)、下スワイプで閉じる、
/// タップで操作ボタンの表示切り替え。2本指で拡大・移動・回転を同時に行える(回転は画像ごとに保存)。
/// 表示している間は閲覧の記録(開いた回数・閲覧時間)を取る。
struct PhotoViewer: View {
    let items: [Item]
    /// お気に入りを切り替えたときに呼ぶ(一覧の表示を合わせるため)
    var onFavorite: ((Item, Bool) -> Void)?
    /// 回転を保存したときに呼ぶ(一覧の値を合わせるため)
    var onRotation: ((Item, Double) -> Void)?
    @State private var index: Int
    @State private var showChrome = true
    @State private var favorites: Set<Int>
    @State private var favoriteError: String?
    @State private var showSlideshow = false
    @State private var slideshowPlaying = false
    @State private var lock = AppLock.shared
    /// 画像ごとの回転(度)
    @State private var rotations: [Int: Double]
    /// 回転の操作中に出す角度
    @State private var liveAngle: Double?
    @State private var saveState: PhotoSaver.State?
    @Environment(\.dismiss) private var dismiss

    init(items: [Item], start: Int, onFavorite: ((Item, Bool) -> Void)? = nil,
         onRotation: ((Item, Double) -> Void)? = nil) {
        self.items = items
        self.onFavorite = onFavorite
        self.onRotation = onRotation
        _index = State(initialValue: start)
        _favorites = State(initialValue: Set(items.filter(\.isFavorite).map(\.id)))
        _rotations = State(initialValue: Dictionary(items.map { ($0.id, $0.rotation ?? 0) }, uniquingKeysWith: { a, _ in a }))
    }

    /// スライドショーに渡す一覧(この画面で変えた回転を反映したもの)
    private var slideshowItems: [Item] {
        items.map { item -> Item in
            var it = item
            it.rotation = rotations[item.id] ?? 0
            return it
        }
    }

    private var currentRotated: Bool {
        guard items.indices.contains(index) else { return false }
        return (rotations[items[index].id] ?? 0) != 0
    }

    private func toggleFavorite() {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        let on = !favorites.contains(item.id)
        if on { favorites.insert(item.id) } else { favorites.remove(item.id) }
        Task {
            do {
                try await API.shared.setFavorite([item.id], on)
                onFavorite?(item, on)
            } catch {
                if on { favorites.remove(item.id) } else { favorites.insert(item.id) }
                favoriteError = error.localizedDescription
            }
        }
    }

    private func saveRotation(_ item: Item, _ degrees: Double) {
        rotations[item.id] = degrees
        onRotation?(item, degrees)
        Task { try? await API.shared.patchItemRotation(item.id, degrees: degrees) }
    }

    private func saveToPhotos() {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        saveState = .saving
        Task {
            saveState = await PhotoSaver.save([item])
            try? await Task.sleep(for: .seconds(1.5))
            saveState = nil
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(items.indices, id: \.self) { i in
                    let item = items[i]
                    ZoomablePhoto(item: item, rotation: rotations[item.id] ?? 0,
                                  onTap: { showChrome.toggle() }, onSwipeDown: { dismiss() },
                                  onRotating: { liveAngle = $0 },
                                  onRotateEnd: { deg in
                                      liveAngle = nil
                                      if deg != (rotations[item.id] ?? 0) { saveRotation(item, deg) }
                                  })
                        .tag(i)
                        .ignoresSafeArea()
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // 回転しているあいだは左右のスワイプで前後に移らない(元の向きに戻すと使える)
            .scrollDisabled(currentRotated || liveAngle != nil)
            .ignoresSafeArea()

            if showChrome {
                HStack {
                    Button { dismiss() } label: { chromeIcon("xmark") }
                        .tint(.white)
                    Spacer()
                    if items.count > 1 {
                        Button { showSlideshow = true } label: { chromeIcon("play.fill") }
                            .tint(.white)
                    }
                    Text("\(index + 1) / \(items.count)")
                        .font(.footnote)
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    Button { saveToPhotos() } label: { chromeIcon("square.and.arrow.down") }
                        .tint(.white)
                        .disabled(saveState == .saving)
                    Button { toggleFavorite() } label: {
                        let on = items.indices.contains(index) && favorites.contains(items[index].id)
                        chromeIcon(on ? "heart.fill" : "heart")
                    }
                    .tint(.white)
                }
                .padding()
                .transition(.opacity)
            }

            if let liveAngle {
                Text("\(Int(liveAngle.rounded()))°")
                    .font(.headline.monospacedDigit())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 80)
                    .allowsHitTesting(false)
            }
            if let saveState {
                VStack {
                    Spacer()
                    Text(saveState.message)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 40)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showChrome)
        .animation(.easeInOut(duration: 0.2), value: saveState)
        .alert("お気に入りを変更できませんでした", isPresented: Binding(get: { favoriteError != nil }, set: { if !$0 { favoriteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(favoriteError ?? "")
        }
        .statusBarHidden(!showChrome)
        .persistentSystemOverlays(showChrome ? .automatic : .hidden)
        // ここから再生。スライドショーで表示した分は閲覧の記録に数えない
        .slideshow(isPresented: $showSlideshow, items: slideshowItems, start: { index },
                   onPlaying: { on in
                       slideshowPlaying = on
                       track()
                   }, onClose: { last in index = last },
                   onRotation: { item, deg in
                       rotations[item.id] = deg
                       onRotation?(item, deg)
                   })
        .onAppear { track() }
        .onChange(of: index) { _, _ in track() }
        .onChange(of: showSlideshow) { _, _ in track() }
        .onChange(of: lock.locked) { _, locked in
            if locked { ViewStats.shared.pause() } else { ViewStats.shared.resume() }
        }
        .onDisappear {
            ViewStats.shared.end()
            Task { await ViewStats.shared.flush() }
        }
    }

    private func chromeIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title3)
            .frame(width: 22, height: 22)
            .padding(12)
            .background(.ultraThinMaterial, in: Circle())
    }

    /// 表示中の画像の計測を始める(設定シートやスライドショーを出している間は止める)。
    private func track() {
        guard items.indices.contains(index), !showSlideshow, !slideshowPlaying else {
            ViewStats.shared.end()
            return
        }
        ViewStats.shared.begin(items[index].id)
    }
}

/// 中間サイズを先に出し、元画像が届いたら差し替える。
struct ZoomablePhoto: View {
    let item: Item
    /// 保存されている回転(度)
    let rotation: Double
    let onTap: () -> Void
    let onSwipeDown: () -> Void
    var onRotating: (Double) -> Void = { _ in }
    var onRotateEnd: (Double) -> Void = { _ in }
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZoomableImageView(image: image, rotation: rotation, onTap: onTap, onSwipeDown: onSwipeDown,
                          onRotating: onRotating, onRotateEnd: onRotateEnd)
            .overlay {
                if image == nil {
                    if failed {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
            }
            .task(id: item.id) {
                if let m = await ImageStore.shared.image(id: item.imageId, variant: .medium, maxPixel: 1600) {
                    image = m
                }
                if Task.isCancelled { return }
                if let o = await ImageStore.shared.image(id: item.imageId, variant: .original, maxPixel: 4096) {
                    image = o
                } else if image == nil {
                    failed = true
                }
            }
    }
}

/// 拡大・移動はスクロールビュー、回転は2本指のひねりで行う。0・90・180・270度の近くでは吸い付く。
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage?
    /// 回転(度)
    let rotation: Double
    let onTap: () -> Void
    let onSwipeDown: () -> Void
    var onRotating: (Double) -> Void = { _ in }
    var onRotateEnd: (Double) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        v.delegate = context.coordinator
        v.setAngle(CGFloat(rotation * .pi / 180))

        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        v.addGestureRecognizer(double)

        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        v.addGestureRecognizer(single)

        let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipeDown(_:)))
        swipe.direction = .down
        swipe.delegate = context.coordinator
        v.addGestureRecognizer(swipe)

        let rotate = UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.rotate(_:)))
        rotate.delegate = context.coordinator
        v.addGestureRecognizer(rotate)
        return v
    }

    func updateUIView(_ v: ZoomScrollView, context: Context) {
        context.coordinator.parent = self
        v.setImage(image)
        if !v.rotating {
            v.setAngle(CGFloat(rotation * .pi / 180))
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomableImageView
        private var baseAngle: CGFloat = 0

        init(_ parent: ZoomableImageView) { self.parent = parent }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ZoomScrollView)?.container
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ZoomScrollView)?.centerImage()
        }

        /// 0・90・180・270度から5度以内なら、その角度に合わせる。
        static func snap(_ a: CGFloat) -> CGFloat {
            let deg = a * 180 / .pi
            let near = (deg / 90).rounded() * 90
            return abs(deg - near) < 5 ? near * .pi / 180 : a
        }

        static func degrees(_ a: CGFloat) -> Double {
            var d = Double(a * 180 / .pi).truncatingRemainder(dividingBy: 360)
            if d < 0 { d += 360 }
            if d >= 359.995 { d = 0 }
            return (d * 100).rounded() / 100
        }

        @objc func rotate(_ g: UIRotationGestureRecognizer) {
            guard let sv = g.view as? ZoomScrollView else { return }
            switch g.state {
            case .began:
                baseAngle = sv.angle
                sv.rotating = true
                parent.onRotating(Self.degrees(baseAngle))
            case .changed:
                let a = Self.snap(baseAngle + g.rotation)
                sv.setLiveAngle(a)
                parent.onRotating(Self.degrees(a))
            case .ended, .cancelled, .failed:
                let deg = Self.degrees(Self.snap(baseAngle + g.rotation))
                sv.rotating = false
                sv.commitAngle(CGFloat(deg * .pi / 180))
                parent.onRotateEnd(deg)
            default:
                break
            }
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? ZoomScrollView else { return }
            if sv.angle != 0 {
                // 回転しているときは、回転と拡大を元に戻す
                sv.commitAngle(0)
                parent.onRotateEnd(0)
            } else if sv.zoomScale > sv.minimumZoomScale + 0.01 {
                sv.setZoomScale(sv.minimumZoomScale, animated: true)
            } else {
                let point = g.location(in: sv.container)
                let scale = min(sv.maximumZoomScale, 3)
                let size = CGSize(width: sv.bounds.width / scale, height: sv.bounds.height / scale)
                sv.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
            }
        }

        @objc func singleTap() { parent.onTap() }

        @objc func swipeDown(_ g: UISwipeGestureRecognizer) {
            guard let sv = g.view as? ZoomScrollView, sv.zoomScale <= sv.minimumZoomScale + 0.01,
                  sv.angle == 0, !sv.rotating else { return }
            parent.onSwipeDown()
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// 画像を回転した外接の大きさの枠(container)に入れ、その枠をスクロールビューで拡大・移動する。
final class ZoomScrollView: UIScrollView {
    let container = UIView()
    let imageView = UIImageView()
    /// 確定している回転(ラジアン)
    private(set) var angle: CGFloat = 0
    /// 2本指で回している最中か
    var rotating = false
    private var laidOutSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        imageView.contentMode = .scaleToFill
        container.addSubview(imageView)
        addSubview(container)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setImage(_ img: UIImage?) {
        guard imageView.image !== img else { return }
        if let old = imageView.image, let img, abs(old.size.width / old.size.height - img.size.width / img.size.height) < 0.01 {
            // 中間サイズ → 元画像の差し替えでは、拡大位置を保ったまま画像だけ替える
            imageView.image = img
            return
        }
        imageView.image = img
        layoutImage()
    }

    /// 保存されている角度を当てる(拡大は元に戻す)。
    func setAngle(_ a: CGFloat) {
        guard abs(a - angle) > 0.0001 else { return }
        angle = a
        layoutImage()
    }

    /// 回している最中は、画像だけを回して見せる(枠の大きさは指を離したときに合わせる)。
    func setLiveAngle(_ a: CGFloat) {
        imageView.transform = CGAffineTransform(rotationAngle: a)
    }

    /// 指を離したら角度を確定し、拡大率と見ていた位置を保ったまま枠を作り直す。
    func commitAngle(_ a: CGFloat) {
        if a == 0 && angle == 0 && zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let z = a == 0 ? 1 : zoomScale
        let fx = contentSize.width > 0 ? (contentOffset.x + bounds.width / 2) / contentSize.width : 0.5
        let fy = contentSize.height > 0 ? (contentOffset.y + bounds.height / 2) / contentSize.height : 0.5
        angle = a
        layoutImage()
        if z > 1.001 {
            zoomScale = z
            centerImage()
            let maxX = max(0, contentSize.width - bounds.width)
            let maxY = max(0, contentSize.height - bounds.height)
            contentOffset = CGPoint(x: min(max(0, fx * contentSize.width - bounds.width / 2), maxX),
                                    y: min(max(0, fy * contentSize.height - bounds.height / 2), maxY))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOutSize {
            laidOutSize = bounds.size
            layoutImage()
        }
    }

    private func layoutImage() {
        guard let img = imageView.image, bounds.width > 0, bounds.height > 0, img.size.width > 0, img.size.height > 0 else { return }
        zoomScale = 1
        let w = img.size.width, h = img.size.height
        let c = abs(cos(angle)), s = abs(sin(angle))
        let bw = w * c + h * s, bh = w * s + h * c
        let fit = min(bounds.width / bw, bounds.height / bh)
        container.transform = .identity
        container.frame = CGRect(x: 0, y: 0, width: bw * fit, height: bh * fit)
        imageView.transform = .identity
        imageView.bounds = CGRect(x: 0, y: 0, width: w * fit, height: h * fit)
        imageView.center = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
        imageView.transform = CGAffineTransform(rotationAngle: angle)
        contentSize = container.frame.size
        minimumZoomScale = 1
        maximumZoomScale = 6
        centerImage()
    }

    func centerImage() {
        let dx = max(0, (bounds.width - contentSize.width) / 2)
        let dy = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
    }
}
