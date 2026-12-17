import Foundation
import ImageIO

nonisolated struct RecordDateFormatKey: Equatable, Sendable {
    let date: Date?
    let locale: Locale
    let calendar: Calendar
    let timeZone: TimeZone
}

actor RecordRowCache {
    static let shared = RecordRowCache()

    private let thumbnails = NSCache<NSData, CGImage>()
    private let dates = NSCache<NSDate, NSString>()
    private var dateStyle: Date.FormatStyle?

    init() {
        thumbnails.countLimit = 128
        thumbnails.totalCostLimit = 24 * 1024 * 1024
        dates.countLimit = 512
    }

    func thumbnail(from data: Data) -> CGImage? {
        guard !data.isEmpty, !Task.isCancelled else { return nil }
        let key = data as NSData
        if let image = thumbnails.object(forKey: key) { return image }
        // 一覧の100×56ptの表示に合わせ、元画像が大きくても縮小してから保持する。
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        else { return nil }
        thumbnails.setObject(
            image, forKey: key, cost: data.count + image.bytesPerRow * image.height)
        return image
    }

    func formattedDate(for key: RecordDateFormatKey) -> String? {
        guard let date = key.date, !Task.isCancelled else { return nil }
        var style = Date.FormatStyle.dateTime.year().month().day().weekday(.abbreviated)
            .hour().minute()
        style.locale = key.locale
        style.calendar = key.calendar
        style.timeZone = key.timeZone
        if dateStyle != style {
            dates.removeAllObjects()
            dateStyle = style
        }
        if let text = dates.object(forKey: date as NSDate) { return text as String }
        let text = style.format(date)
        dates.setObject(text as NSString, forKey: date as NSDate)
        return text
    }
}
