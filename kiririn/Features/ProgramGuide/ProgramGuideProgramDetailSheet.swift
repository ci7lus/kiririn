import SwiftUI

struct ProgramGuideProgramDetailSheetView: View {
    let selection: ProgramSelection
    let onClose: () -> Void

    var body: some View {
        ProgramInfoNavigationStack(onClose: onClose) {
            ScrollView {
                ProgramInfoContentView(
                    program: selection.program,
                    serviceName: selection.service.name
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 320)
        #endif
        #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        #endif
    }
}

struct ProgramInfoNavigationStack<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("番組詳細")
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if #available(iOS 26, macOS 26, *) {
                            Button(role: .close, action: onClose)
                        } else {
                            Button("閉じる", action: onClose)
                        }
                    }
                }
        }
    }
}
