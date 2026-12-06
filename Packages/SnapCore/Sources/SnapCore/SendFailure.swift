import Foundation

/// What the LCD's sign says when a send fails: a number and a word, short
/// enough for the one-line sign at the end of the date row.
public enum SendFailure {
    public enum Kind: Equatable, Sendable {
        case http(status: Int, text: String)   // the server answered; `text` is its own one-line answer ("" if it gave none)
        case transport(code: Int)              // URLError code: no answer at all
        case noSecret, saveFailed, badImage, other
    }

    public static func sign(_ kind: Kind, _ lang: Language) -> String {
        let de = lang == .de
        switch kind {
        case .http(let status, let text):
            switch status {
            case 400:
                let word = text.contains("JPEG") ? "NOT JPEG" : text.contains("filename") ? "FILENAME" : "REQUEST"
                return "400 \(word)"
            case 401: return "401 SECRET"
            case 405: return "405 HTTPS/POST"
            case 413: return de ? "413 ZU GROSS" : "413 TOO BIG"
            case 429: return de ? "429 ZU OFT" : "429 TOO OFTEN"
            case 502:
                if let range = text.range(of: #"GitHub answered (\d+)"#, options: .regularExpression),
                   let code = text[range].split(separator: " ").last {
                    return "502·\(code) GITHUB"
                }
                return "502 GITHUB"
            default: return "\(status) SERVER"
            }
        case .transport(let code):
            switch code {
            case -1009: return de ? "-1009 KEIN NETZ" : "-1009 OFFLINE"
            case -1001: return "-1001 TIMEOUT"
            default:    return de ? "\(code) NETZ" : "\(code) NETWORK"
            }
        case .noSecret:   return de ? "E01 KEIN SECRET" : "E01 NO SECRET"
        case .saveFailed: return de ? "E02 SPEICHERN" : "E02 SAVING"
        case .badImage:   return de ? "E03 BILD" : "E03 IMAGE"
        case .other:      return de ? "E00 FEHLER" : "E00 ERROR"
        }
    }
}
