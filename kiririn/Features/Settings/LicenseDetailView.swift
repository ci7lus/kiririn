import SwiftUI

struct LicenseDetailView<Dependencies: View>: View {
    let name: String
    let distributionURL: URL?
    let license: String?
    let version: String?
    let introduction: String?
    private let dependencies: Dependencies

    init(
        name: String, distributionURL: URL? = nil, license: String?, version: String? = nil,
        introduction: String? = nil,
        @ViewBuilder dependencies: () -> Dependencies = { EmptyView() }
    ) {
        self.name = name
        self.distributionURL = distributionURL
        self.license = license
        self.version = version
        self.introduction = introduction
        self.dependencies = dependencies()
    }

    var body: some View {
        Form {
            if introduction != nil || version != nil || distributionURL != nil {
                Section {
                    if let introduction {
                        Text(introduction)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let version {
                        LabeledContent("バージョン", value: version)
                    }
                    if let distributionURL {
                        Link("配布元", destination: distributionURL)
                    }
                }
            }

            dependencies

            Section("ライセンス") {
                if let license, !license.isEmpty {
                    Text(license)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("ライセンス情報が見つかりません")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(name)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
