import SwiftUI

private func pair(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(UIColor { t in
        let c = t.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: CGFloat(c >> 16 & 255) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: 1)
    })
}
let fill = pair(0xB25233, 0xB25233)  // behind white text
let accent = pair(0xB25233, 0xF08A6B)
let bad = pair(0xB3261E, 0xFF6961)
let good = pair(0x1F7A36, 0x30D158)

struct Item: Decodable, Identifiable {
    let id: String, url: String, status: String, seen: Bool, added: String
    let note: String?, file: String?, author: String?, error: String?
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The server knows its owner by the Tailscale login, so the app holds no key.
enum Inbox {
    static let base = URL(string: Bundle.main.object(forInfoDictionaryKey: "InboxURL") as! String)!  // build.sh writes it
    private struct Reply: Decodable { let message: String; let items: [Item]? }

    static func request(_ path: String) -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.setValue("1", forHTTPHeaderField: "X-Claude-Inbox")
        return r
    }

    private static func check(_ work: () async throws -> (Data, URLResponse)) async throws -> Reply {
        let data: Data, response: URLResponse
        do { (data, response) = try await work() } catch let e as URLError {
            throw e.code == .cancelled ? e : Problem("Can't reach your server. Turn on Tailscale, then try again.")
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Problem("The server gave an unexpected answer. Try again.") }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem(reply.message) }
        return reply
    }

    static func items() async throws -> [Item] {
        try await check { try await URLSession.shared.data(for: request("items")) }.items ?? []
    }

    static func send(link: URL, note: String) async throws {
        var r = request("add")
        r.httpMethod = "POST"
        let body = try JSONEncoder().encode(["url": link.absoluteString, "note": note])
        _ = try await check { try await URLSession.shared.upload(for: r, from: body) }
    }

    static func send(file: URL, note: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        var r = request("upload")
        r.httpMethod = "POST"
        r.setValue(note.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "X-Note")
        _ = try await check { try await URLSession.shared.upload(for: r, fromFile: file, delegate: Progress(progress)) }
    }

    private final class Progress: NSObject, URLSessionTaskDelegate {
        let report: @Sendable (Double) -> Void
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData n: Int64, totalBytesSent sent: Int64, totalBytesExpectedToSend total: Int64) {
            if total > 0 { report(Double(sent) / Double(total)) }
        }
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    var color = fill
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(color, in: .rect(cornerRadius: 18, style: .continuous))
            .scaleEffect(configuration.isPressed && !still ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

extension View {
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }
}
