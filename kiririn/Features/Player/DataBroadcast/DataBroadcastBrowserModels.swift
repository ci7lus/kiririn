import CoreGraphics
import Foundation
import Observation

/// MMTの映像枠は放送画面に対する比率で保持し、表示先の変更時にも同じ枠を使う。
nonisolated struct MMTDisplayLayout {
    let aspectRatio: CGFloat
    let unitVideoRect: CGRect?

    func stageFrame(in surface: CGRect) -> CGRect {
        let width = min(surface.width, surface.height * aspectRatio)
        let height = width / aspectRatio
        return CGRect(
            x: surface.midX - width / 2, y: surface.midY - height / 2,
            width: width, height: height)
    }

    func videoFrame(in stage: CGRect) -> CGRect {
        guard let rect = unitVideoRect else { return stage }
        return CGRect(
            x: stage.minX + rect.minX * stage.width, y: stage.minY + rect.minY * stage.height,
            width: rect.width * stage.width, height: rect.height * stage.height)
    }
}

@MainActor @Observable
final class DataBroadcastLayout<Value: Equatable> {
    private(set) var value: Value
    @ObservationIgnored private var pendingValue: Value?
    @ObservationIgnored private var updateTask: Task<Void, Never>?

    init(_ value: Value) {
        self.value = value
    }

    func schedule(_ next: Value) {
        if let pendingValue, pendingValue == next { return }
        cancelPending()
        guard value != next else { return }
        pendingValue = next
        updateTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.pendingValue = nil
            self.updateTask = nil
            self.value = next
        }
    }

    func reset(to value: Value) {
        cancelPending()
        if self.value != value { self.value = value }
    }

    func cancelPending() {
        updateTask?.cancel()
        updateTask = nil
        pendingValue = nil
    }
}

/// 読み込みごとにページを区別し、置き換え前のページから届いたメッセージを無視する。
nonisolated enum BMLPageIdentity {
    private static let queryName = "page"

    static func url(base: URL, page: UInt64) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: queryName, value: String(page))]
        return components.url
    }

    static func page(of url: URL?) -> UInt64? {
        guard let url,
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let value = components.queryItems?.first(where: { $0.name == queryName })?.value
        else { return nil }
        return UInt64(value)
    }
}

/// WebContentプロセスの異常終了が続くときに再読み込みを打ち切る。
nonisolated struct BMLBrowserReloadLimit {
    private static let maximumReloads = 3
    private static let window: TimeInterval = 60
    private var reloads: [Date] = []

    mutating func allowsReload(at now: Date) -> Bool {
        reloads.removeAll { now.timeIntervalSince($0) >= Self.window }
        guard reloads.count < Self.maximumReloads else { return false }
        reloads.append(now)
        return true
    }
}

/// 押下中のキーを物理キーごとに覚え、離した通知を確実に対応付ける。
nonisolated struct BMLHeldKeys<Code: Hashable, Key> {
    private var held: [Code: Key] = [:]

    mutating func press(_ code: Code, key: Key) {
        held[code] = key
    }

    mutating func release(_ code: Code) -> Key? {
        held.removeValue(forKey: code)
    }

    mutating func releaseAll() -> [Key] {
        defer { held.removeAll() }
        return Array(held.values)
    }
}
