import LicenseList
import SwiftUI
import VLCKitAssets

struct LicenseListView: View {
    private let libraries = Library.libraries.filter { !$0.isLibkirino }

    private static let html5Notices: String? = {
        let texts = ["libaribhtml5.LICENSE.txt", "libaribhtml5.NOTICES.md"].compactMap { name in
            BMLURLSchemeHandler.resourceURL(for: URL(fileURLWithPath: "/\(name)"))
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }()

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    LibkirinoAboutView()
                } label: {
                    Text("libkirino")
                }
                NavigationLink {
                    VLCKitAboutView()
                } label: {
                    Text("VLCKit")
                }
                NavigationLink {
                    WebBMLAboutView()
                } label: {
                    Text("web-bml")
                }
                NavigationLink {
                    LicenseDetailView(name: "libaribhtml5.js", license: Self.html5Notices)
                } label: {
                    Text("libaribhtml5.js")
                }
                NavigationLink {
                    SourceHanSansAboutView()
                } label: {
                    Text("源ノ角ゴシック（Source Han Sans）")
                }
                ForEach(libraries) { library in
                    NavigationLink {
                        LicenseDetailView(
                            name: library.name, distributionURL: library.url,
                            license: library.licenseBody)
                    } label: {
                        Text(library.name)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("権利表記")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct WebBMLAboutView: View {
    private let distributionURL = URL(string: "https://github.com/otya128/web-bml")!
    private let license = """
        MIT License

        Copyright (c) 2022 otya

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.
        """

    var body: some View {
        LicenseDetailView(name: "web-bml", distributionURL: distributionURL, license: license)
    }
}

private struct SourceHanSansAboutView: View {
    private static let licenseNotices: String? = {
        guard let url = Bundle.main.url(forResource: "SourceHanSans-LICENSE", withExtension: "txt")
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    var body: some View {
        LicenseDetailView(
            name: "源ノ角ゴシック（Source Han Sans）",
            distributionURL: URL(
                string: "https://github.com/adobe-fonts/source-han-sans/releases/tag/2.005R"),
            license: Self.licenseNotices)
    }
}

private struct VLCKitAboutView: View {
    private let distributionURL = URL(string: "https://github.com/neneka/vlckit")!
    private let licenseNotices = VLCKitAssets.licenseNotices

    var body: some View {
        LicenseDetailView(
            name: "VLCKit", distributionURL: distributionURL,
            license: licenseNotices.first { $0.name == "VLCKit" }?.text,
            introduction: """
                本アプリはVLCKitをGNU Lesser General Public License v2.1の規定に基づき動的にリンクして使用しています。
                ユーザーは、LGPLの条項に従ってVLCKitのソースコードを入手、改変、および再配布する権利を有します。
                """
        ) {
            Section("依存ライブラリ") {
                if licenseNotices.isEmpty {
                    Text("ライセンス情報が見つかりません")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(licenseNotices.filter { $0.name != "VLCKit" }) { notice in
                        NavigationLink {
                            LicenseDetailView(name: notice.name, license: notice.text)
                        } label: {
                            Text(notice.name)
                        }
                    }
                }
            }
        }
    }
}

#Preview("権利表記") {
    NavigationStack {
        LicenseListView()
    }
}

#Preview("VLCKitについて") {
    NavigationStack {
        VLCKitAboutView()
    }
}
