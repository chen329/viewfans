import UIKit

/// 拡大表示での閲覧の記録(開いた回数と閲覧時間)。端末にためて、まとめてサーバーへ送る。
/// 1秒未満の表示は数えず、1回あたり30分で打ち切る。アプリが前面にない間は計測を止める。
@MainActor
final class ViewStats {
    static let shared = ViewStats()
    static let minSeconds: TimeInterval = 1
    static let maxSeconds: TimeInterval = 30 * 60

    struct Entry: Codable {
        var count: Int
        var seconds: Double
    }

    /// 送信中の束。送れなかったら同じ ID のまま再送する(サーバーは同じ ID を1回だけ足す)
    struct Batch: Codable {
        let id: String
        let views: [Int: Entry]
    }

    private var pending: [Int: Entry]
    private var outgoing: Batch?
    private var sending = false

    private var currentItem: Int?
    private var startedAt: Date?
    private var accumulated: TimeInterval = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []

    private init() {
        let d = UserDefaults.standard
        pending = d.data(forKey: "views.pending").flatMap { try? JSONDecoder().decode([Int: Entry].self, from: $0) } ?? [:]
        outgoing = d.data(forKey: "views.outgoing").flatMap { try? JSONDecoder().decode(Batch.self, from: $0) }

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in ViewStats.shared.pause() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in ViewStats.shared.resume() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in ViewStats.shared.flushInBackground() }
        })
    }

    /// 起動時に呼ぶ。前回送れなかった分を送る。
    func start() {
        Task { await flush() }
    }

    // MARK: - 計測

    /// この画像の表示を始める。表示中だった画像は区切って記録する。
    func begin(_ itemId: Int) {
        end()
        currentItem = itemId
        accumulated = 0
        startedAt = UIApplication.shared.applicationState == .active && !AppLock.shared.locked ? Date() : nil
    }

    /// 表示をやめる(拡大表示を閉じた、スライドショーに切り替えたなど)。
    func end() {
        pause()
        guard let id = currentItem else { return }
        currentItem = nil
        let seconds = min(accumulated, Self.maxSeconds)
        accumulated = 0
        guard seconds >= Self.minSeconds else { return }
        var e = pending[id] ?? Entry(count: 0, seconds: 0)
        e.count += 1
        e.seconds += seconds
        pending[id] = e
        save()
    }

    /// 一時的に止める(バックグラウンド、ロック画面)。
    func pause() {
        if let s = startedAt {
            accumulated += Date().timeIntervalSince(s)
            startedAt = nil
        }
    }

    func resume() {
        guard currentItem != nil, startedAt == nil, !AppLock.shared.locked,
              UIApplication.shared.applicationState == .active else { return }
        startedAt = Date()
    }

    // MARK: - 送信

    func flush() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while true {
            if outgoing == nil {
                guard !pending.isEmpty else { return }
                outgoing = Batch(id: UUID().uuidString, views: pending)
                pending = [:]
                save()
            }
            guard let batch = outgoing else { return }
            do {
                try await API.shared.sendViews(batchId: batch.id,
                                               views: batch.views.map { (id: $0.key, count: $0.value.count, seconds: $0.value.seconds) })
                outgoing = nil
                save()
            } catch {
                // 送れなかった束は残し、次の機会に同じ ID で再送する
                return
            }
        }
    }

    private func flushInBackground() {
        pause()
        guard !pending.isEmpty || outgoing != nil else { return }
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask {
                Task { @MainActor in ViewStats.shared.endBackgroundTask() }
            }
        }
        Task {
            await flush()
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(pending), forKey: "views.pending")
        if let outgoing {
            d.set(try? JSONEncoder().encode(outgoing), forKey: "views.outgoing")
        } else {
            d.removeObject(forKey: "views.outgoing")
        }
    }
}
