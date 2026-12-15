import SwiftUI
import WebKit

struct BMLTextInputView: View {
    let session: DataBroadcastSession?

    @State private var isPresented = false
    @State private var text = ""

    var body: some View {
        let request = session?.inputRequest
        Color.clear
            .alert("文字入力", isPresented: $isPresented, presenting: request) { request in
                let submit: () -> Void = { session?.submitInput(text, requestId: request.id) }
                Group {
                    if request.isSecure {
                        SecureField("パスワード", text: $text)
                    } else {
                        TextField("入力内容", text: $text)
                    }
                }
                #if os(iOS)
                    .keyboardType(request.keyboardType)
                    .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .onSubmit(submit)

                Button("キャンセル", role: .cancel) { session?.cancelInput(requestId: request.id) }
                Button("決定", action: submit)
                    #if os(macOS)
                        .keyboardShortcut(.defaultAction)
                    #endif
            } message: { request in
                Text(request.inputDescription)
            }
            .task(id: request?.id) {
                isPresented = false
                guard let request else {
                    text = ""
                    return
                }
                // 入力要求が続くときは、前のアラートが閉じてから次を表示する。
                if let window = session?.webView.window {
                    #if os(macOS)
                        if window.attachedSheet != nil {
                            let dismissals = NotificationCenter.default.notifications(
                                named: NSWindow.didEndSheetNotification, object: window
                            )
                            for await _ in dismissals { break }
                        }
                    #else
                        while window.rootViewController?.presentedViewController
                            is UIAlertController
                        {
                            guard !Task.isCancelled else { return }
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                    #endif
                }
                guard !Task.isCancelled else { return }
                text = request.value
                isPresented = true
            }
    }
}

extension DataBroadcastSession.InputRequest {
    fileprivate var inputDescription: String {
        let characters =
            switch characterType {
            case "number": "半角数字"
            case "alphabet": "半角英字・記号"
            case "hankaku": "半角英数字・記号"
            case "zenkaku": "全角文字"
            case "katakana": "全角カタカナ"
            case "hiragana": "ひらがな"
            default: "文字を入力してください"
            }
        return maxLength > 0 ? "\(characters)（最大\(maxLength)文字）" : characters
    }

    #if os(iOS)
        fileprivate var keyboardType: UIKeyboardType {
            switch characterType {
            case "number": .asciiCapableNumberPad
            case "alphabet", "hankaku": .asciiCapable
            default: .default
            }
        }
    #endif
}
