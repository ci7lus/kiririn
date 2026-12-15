import LicenseList
import SwiftUI

extension Library {
    var isLibkirino: Bool { name == "libkirino" || name == "KirinoPlayer" }
}

struct LibkirinoAboutView: View {
    private let library = Library.libraries.first(where: \.isLibkirino)
    private let licenseInfo = LibkirinoLicenseInfo.bundled

    private var license: String? {
        if let body = library?.licenseBody, !body.isEmpty { return body }
        return licenseInfo?.product.license
    }

    var body: some View {
        LicenseDetailView(
            name: "libkirino", distributionURL: library?.url,
            license: license, version: licenseInfo?.product.version
        ) {
            Section("依存ライブラリ") {
                if let dependencies = licenseInfo?.dependencies, !dependencies.isEmpty {
                    ForEach(dependencies) { dependency in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(dependency.name)
                                if let version = dependency.version {
                                    Text(version)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(dependency.license)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    Text("ライセンス情報が見つかりません")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

#Preview("libkirinoについて") {
    NavigationStack {
        LibkirinoAboutView()
    }
}
