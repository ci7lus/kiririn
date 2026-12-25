import Foundation
import Sentry

/// Sentryが自動で集める情報のうち、番組名や接続先などが入りうる自由文を送らない。
/// 文字列の一部を伏せるのではなく、取りうる値が決まっている項目だけを残す。
nonisolated enum CrashPrivacyFilter {
    /// アプリが値の種類を限定して記録するパンくずの分類。
    static let playbackCategory = "playback"

    private static let allowedBreadcrumbKeys: Set<String> = [
        "action", "beingPresented", "is_window_rootViewController", "level", "orientation",
        "plugged", "position", "screen", "state", "window_isKeyWindow",
    ]
    private static let allowedContexts: Set<String> = [
        "app", "culture", "device", "os", "playback", "runtime", "trace",
    ]
    private static let allowedMechanismKeys: Set<String> = [
        "app_hang_duration", "relevant_address",
    ]
    /// 例外の値がSDKの作る停止時間だけになる種類。
    private static let mechanismsWithGeneratedValue: Set<String> = [
        "AppHang", "mx_hang_diagnostic",
    ]
    private static let systemImagePrefixes = [
        "/System/", "/usr/lib/", "/Applications/", "/private/var/containers/", "/var/containers/",
    ]

    static func filter(_ breadcrumb: Breadcrumb) -> Breadcrumb {
        guard breadcrumb.category != playbackCategory else { return breadcrumb }
        breadcrumb.message = nil
        for key in (breadcrumb.data ?? [:]).keys where !allowedBreadcrumbKeys.contains(key) {
            breadcrumb.setData(value: nil, key: key)
        }
        return breadcrumb
    }

    static func filter(_ event: Event) -> Event {
        event.message = nil
        event.extra = nil
        event.request = nil
        event.serverName = nil
        event.context = event.context?.filter { allowedContexts.contains($0.key) }
        // 更新前の版で記録したクラッシュは、更新後の初回起動で送られる。
        event.breadcrumbs = event.breadcrumbs?.map { filter($0) }
        for exception in event.exceptions ?? [] { filter(exception) }
        for thread in event.threads ?? [] { filter(thread.stacktrace) }
        filter(event.stacktrace)
        for image in event.debugMeta ?? [] {
            image.codeFile = image.codeFile.map(imagePath)
        }
        return event
    }

    /// 例外の理由は自由文なので送らない。シグナルやアドレスはmechanismに数値で残る。
    private static func filter(_ exception: Exception) {
        let mechanism = exception.mechanism
        if !mechanismsWithGeneratedValue.contains(mechanism?.type ?? "") {
            exception.value = nil
        }
        // この種類だけは、SDKが理由の文から型名を切り出す。
        if mechanism?.type == "user" { exception.type = "User Reported Exception" }
        mechanism?.desc = nil
        mechanism?.data = mechanism?.data?.filter { allowedMechanismKeys.contains($0.key) }
        filter(exception.stacktrace)
    }

    private static func filter(_ stacktrace: SentryStacktrace?) {
        for frame in stacktrace?.frames ?? [] {
            frame.package = frame.package.map(imagePath)
        }
    }

    /// ホームフォルダーなどに置いたアプリのパスには利用者名が入るため、ファイル名だけにする。
    private static func imagePath(_ path: String) -> String {
        if systemImagePrefixes.contains(where: path.hasPrefix) { return path }
        return (path as NSString).lastPathComponent
    }
}
