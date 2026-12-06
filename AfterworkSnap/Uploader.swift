import Foundation
import SnapCore

enum UploadError: LocalizedError {
    case noSecret
    case refused(status: Int, text: String)   // `text`: the endpoint's own one-line answer, "" if it gave none
    var errorDescription: String? {
        switch self {
        case .noSecret:                       "No upload secret on this phone."
        case .refused(let status, let text):  text.isEmpty ? "Server answered \(status)." : text
        }
    }
}

enum Uploader {
    static let endpoint = URL(string: "https://snap.afterworkphotos.com/upload.php")!

    /// 200 and 201 are success; any other answer's text is the error.
    static func send(_ jpeg: Data) async throws {
        guard let secret = Secret.read() else { throw UploadError.noSecret }
        let name = try Filename.from(jpeg: jpeg)
        let request = UploadRequest.build(jpeg: jpeg, secret: secret, filename: name, endpoint: endpoint)
        let (body, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        guard code == 200 || code == 201 else {
            // Only the endpoint's own one-line answers are shown; anything
            // else (a host's HTML error page) is just its status code.
            let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let plain = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").hasPrefix("text/plain")
            throw UploadError.refused(status: code, text: plain && text.count <= 120 ? text : "")
        }
    }
}
