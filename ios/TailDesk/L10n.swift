import Foundation

// 畫面上的文字都放在 Resources/<語言>.lproj/Localizable.strings，這裡是唯一的入口。
// 用哪個語言由系統決定（使用者的語言清單對上 App 有的語言）；對不上時用英文（專案的開發語言）。
// App 裡沒有切換語言的選項。
// 鍵的名字盡量和 Android 的 strings.xml 一樣。參數一律用 %@（多個時用 %1$@、%2$@），數字先轉成字串再傳。

/// 查字串表。沒有參數就原樣回傳；有參數就照格式填進去。
func L(_ key: String, _ args: String...) -> String {
    return localizedText(key, args)
}

private func localizedText(_ key: String, _ args: [String]) -> String {
    let format: String = NSLocalizedString(key, comment: "")
    if args.isEmpty {
        return format
    }
    let boxed: [CVarArg] = args.map { $0 as NSString }
    return String(format: format, locale: Locale.current, arguments: boxed)
}

extension LocalizedMessage {
    /// 這則訊息在目前語言下的文字
    var text: String {
        var filled: [String] = []
        for arg in args {
            switch arg {
            case .text(let value):
                filled.append(value)
            case .message(let nested):
                filled.append(nested.text)
            }
        }
        return localizedText(key, filled)
    }
}

extension UserNotice {
    /// 顯示給使用者的文字。要說哪一句由 `SessionDecisions.swift` 的 `message` 決定。
    var text: String {
        return message.text
    }
}
