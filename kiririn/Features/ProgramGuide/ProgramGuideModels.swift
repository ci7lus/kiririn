import Foundation

struct ProgramSelection: Identifiable {
    let program: Program
    let service: TVService

    var id: String { program.id }
}

struct GuideChannel: Identifiable, Equatable {
    let id: String
    let service: TVService
    let programs: [Program]
    let labels: [ProgramGuideLabel]

    nonisolated init(id: String, service: TVService, programs: [Program]) {
        self.id = id
        self.service = service
        self.programs = programs
        self.labels = programs.map(ProgramGuideLabel.init)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.service.contentSnapshot == rhs.service.contentSnapshot
            && lhs.programs == rhs.programs
    }
}

// 番組表の読み込み時に放送記号の位置と表示用のテキストをまとめて準備する。
nonisolated struct ProgramGuideLabel: Equatable, Sendable {
    let title: BroadcastString
    let description: BroadcastString?
    let timeRange: String

    init(program: Program) {
        let name = program.name.trimmingCharacters(in: .whitespacesAndNewlines)
        title = BroadcastString(name.isEmpty ? "番組名なし" : name)
        if let text = program.desc?.compactedLines, !text.isEmpty {
            description = BroadcastString(text)
        } else {
            description = nil
        }
        let start = Self.timeFormatter.string(from: program.startAt)
        let end =
            program.duration > 0 && program.endAt > program.startAt
            ? Self.timeFormatter.string(from: program.endAt) : "(終了時刻未定)"
        timeRange = "\(start) - \(end)"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

struct ProgramSearchResult: Identifiable {
    let program: Program
    let service: TVService

    var id: String { "\(service.id)-\(program.id)" }

    static func results(for programs: [Program], services: [TVService]) -> [Self] {
        let byChannel = Dictionary(
            uniqueKeysWithValues: services.map { ($0.unifiedServiceKey, $0) })
        return programs.compactMap { program in
            let key = "\(program.networkId)-\(program.serviceId)"
            guard let service = byChannel[key] else { return nil }
            return Self(program: program, service: service)
        }
    }
}
