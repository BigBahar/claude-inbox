import AVFoundation
import Intents
import SwiftUI
import UniformTypeIdentifiers

@objc(ShareViewController) final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.close = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { await model.load(providers) }
    }
}

@MainActor final class ShareModel: ObservableObject {
    enum Step: Equatable { case loading, ready, sending(Double), sent, failed(String), empty }
    @Published var step = Step.loading
    @Published var note = ""
    @Published var link: URL?
    @Published var files: [URL] = []
    @Published var thumbs: [UIImage] = []
    var close: () -> Void = {}
    @Published var skipped = 0
    private var done = 0  // files and link already sent, so trying again never sends one twice
    private var linkSent = false

    func load(_ providers: [NSItemProvider]) async {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                if let f = await movie(p) { files.append(f); thumbs.append(await frame(f)) } else { skipped += 1 }
            } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if let (f, t) = await picture(p) { files.append(f); thumbs.append(t) } else { skipped += 1 }
            } else {
                for type in [UTType.url.identifier, UTType.plainText.identifier] where link == nil && p.hasItemConformingToTypeIdentifier(type) {
                    link = webLink(try? await p.loadItem(forTypeIdentifier: type))
                }
            }
        }
        step = link == nil && files.isEmpty ? .empty : .ready
    }

    /// Deletes this app's own copies of the shared files.
    func finish() {
        for f in files { try? FileManager.default.removeItem(at: f) }
        close()
    }

    func send() async {
        step = .sending(0)
        do {
            if note.count > 1900 { throw Problem("The note is too long. Keep it under 1900 characters.") }
            for f in files where (try f.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 300 << 20 {
                throw Problem("A video is over 300 MB. Trim it in Photos, then share it again.")
            }
            if let link, !linkSent { try await Inbox.send(link: link, note: note); linkSent = true }
            let total = Double(files.count)
            while done < files.count {
                let n = Double(done)
                try await Inbox.send(file: files[done], note: note) { part in
                    Task { @MainActor in if case .sending = self.step { self.step = .sending((n + part) / total) } }
                }
                done += 1
            }
            step = .sent
            UIAccessibility.post(notification: .announcement, argument: "Sent")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await suggest()
            try? await Task.sleep(for: .seconds(0.9))
            finish()
        } catch {
            step = .failed(error.localizedDescription)
            UIAccessibility.post(notification: .announcement, argument: error.localizedDescription)
        }
    }

    /// Tells iOS that Claude is someone you share with, so it may offer Claude in the people row.
    private func suggest() async {
        let claude = INPerson(personHandle: INPersonHandle(value: "claude", type: .unknown), nameComponents: nil, displayName: "Claude",
                              image: nil, contactIdentifier: nil, customIdentifier: "claude")
        let intent = INSendMessageIntent(recipients: [claude], outgoingMessageType: .outgoingMessageText, content: nil, speakableGroupName: INSpeakableString(spokenPhrase: "Claude"),
                                         conversationIdentifier: "claude", serviceName: nil, sender: nil, attachments: nil)
        let face = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 180)).image { c in
            UIColor(fill).setFill(); c.fill(CGRect(x: 0, y: 0, width: 180, height: 180))
            let s = UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 80, weight: .semibold))!.withTintColor(.white)
            s.draw(at: CGPoint(x: 90 - s.size.width / 2, y: 90 - s.size.height / 2))
        }
        if let png = face.pngData() { intent.setImage(INImage(imageData: png), forParameterNamed: \.speakableGroupName) }
        let act = INInteraction(intent: intent, response: nil)
        act.direction = .outgoing
        try? await act.donate()
    }

    private func webLink(_ item: NSSecureCoding?) -> URL? {
        let text = (item as? URL)?.absoluteString ?? (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return text.firstMatch(of: /https?:\/\/[^\s<>"']+/).flatMap { URL(string: String($0.output.replacing(/^http:/, with: "https:"))) }
    }

    private func movie(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in
            _ = p.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                guard let url else { return c.resume(returning: nil) }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
                c.resume(returning: (try? FileManager.default.copyItem(at: url, to: copy)).map { copy })
            }
        }
    }

    private func frame(_ url: URL) async -> UIImage {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 900, height: 900)
        return (try? await g.image(at: .zero).image).map { UIImage(cgImage: $0) } ?? UIImage(systemName: "video")!
    }

    /// Makes a JPEG of at most 3000 pixels, whatever the phone saved (PNG, HEIC). ImageIO keeps memory low.
    private func picture(_ p: NSItemProvider) async -> (URL, UIImage)? {
        var data: Data? = await withCheckedContinuation { c in
            _ = p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { d, _ in c.resume(returning: d) }
        }
        if data == nil { data = (try? await p.loadItem(forTypeIdentifier: UTType.image.identifier) as? UIImage)?.pngData() }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        func scaled(_ size: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                            kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard let full = scaled(3000), let small = scaled(900), let jpeg = UIImage(cgImage: full).jpegData(compressionQuality: 0.9),
              (try? jpeg.write(to: file)) != nil else { return nil }
        return (file, UIImage(cgImage: small))
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    @FocusState private var typing: Bool

    private var busy: Bool { if case .sending = model.step { true } else { model.step == .sent } }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Send to Claude").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.finish() } label: {
                    Image(systemName: "xmark").font(.subheadline.bold()).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).background(Color(.tertiarySystemFill), in: .circle)
                }
                .accessibilityLabel("Close")
            }
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.step != .empty {
                TextField("Note for Claude (optional)", text: $model.note, axis: .vertical)
                    .lineLimit(1...4).focused($typing).disabled(busy)
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(typing ? accent : .clear, lineWidth: 2))
                if model.skipped > 0 {
                    Text("\(model.skipped) of these couldn't be read and won't be sent.").font(.subheadline).foregroundStyle(bad)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if case .failed(let why) = model.step {
                    Label(why, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(bad)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { typing = false; Task { await model.send() } } label: { label }
                    .buttonStyle(MainButton(color: model.step == .sent ? Color(red: 0.12, green: 0.48, blue: 0.21) : fill))
                    .disabled(model.step == .loading || busy)
            }
        }
        .padding(20)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    @ViewBuilder private var label: some View {
        switch model.step {
        case .sending(let p): Text(p > 0 && !model.files.isEmpty ? "Sending \(Int(p * 100))%" : "Sending…").monospacedDigit()
        case .sent: Label("Sent", systemImage: "checkmark")
        case .failed: Text("Try again")
        default: Text("Send")
        }
    }

    @ViewBuilder private var preview: some View {
        if model.step == .loading {
            Text("Getting it ready…").foregroundStyle(.secondary)
        } else if model.step == .empty {
            VStack(spacing: 8) {
                Image(systemName: "questionmark.square.dashed").font(.largeTitle).foregroundStyle(.secondary)
                Text(model.skipped > 0 ? "Couldn't read this" : "Nothing here to send").font(.headline)
                Text("Claude takes links, pictures and videos.").font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 12) {
                if let link = model.link {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(link.host() ?? "Link", systemImage: "link").font(.headline)
                        Text(link.absoluteString).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }.card()
                }
                if !model.thumbs.isEmpty { pictures } else { Spacer(minLength: 0) }
            }
        }
    }

    @ViewBuilder private var pictures: some View {
        if model.thumbs.count == 1 {
            Image(uiImage: model.thumbs[0]).resizable().scaledToFit()
                .clipShape(.rect(cornerRadius: 22, style: .continuous)).accessibilityLabel(model.files[0].pathExtension == "mov" ? "Video to send" : "Picture to send")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                    ForEach(model.thumbs.indices, id: \.self) { i in
                        Color.clear.aspectRatio(0.75, contentMode: .fit)
                            .overlay(Image(uiImage: model.thumbs[i]).resizable().scaledToFill())
                            .clipShape(.rect(cornerRadius: 16, style: .continuous))
                            .accessibilityElement().accessibilityLabel("Item \(i + 1) of \(model.thumbs.count)")
                    }
                }
            }
        }
    }
}
