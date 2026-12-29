import BackgroundTasks
import SwiftUI
import UserNotifications

private let updateTask = "com.bigbahar.sendtoclaude.update"

struct Release: Decodable {
    let version: String, build: Int
    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var currentBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    /// The newer version waiting on the server, or nil when this one is the newest.
    static func waiting() async throws -> Release? {
        let (data, _) = try await URLSession.shared.data(for: Inbox.request("app/version.json"))
        let r = try JSONDecoder().decode(Release.self, from: data)
        return r.build > currentBuild ? r : nil
    }

    static func planCheck() {
        let r = BGAppRefreshTaskRequest(identifier: updateTask)
        r.earliestBeginDate = .now + 6 * 3600
        try? BGTaskScheduler.shared.submit(r)
    }

    static func checkInBackground() async {
        planCheck()
        guard let r = try? await waiting(), UserDefaults.standard.integer(forKey: "told") < r.build else { return }
        let c = UNMutableNotificationContent()
        c.title = "Update ready"
        c.body = "Send to Claude \(r.version) can be installed. Open the app and tap Update."
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "update", content: c, trigger: nil))
        UserDefaults.standard.set(r.build, forKey: "told")
    }
}

@main struct SendToClaudeApp: App {
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup { HomeView().tint(accent) }
            .onChange(of: phase) { _, now in if now == .background { Release.planCheck() } }
            .backgroundTask(.appRefresh(updateTask)) { await Release.checkInBackground() }
    }
}

struct HomeView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var items: [Item]?
    @State private var problem: String?
    @State private var update: Release?
    @State private var checked = "Checking for updates…"
    @AppStorage("hintClosed") private var hintClosed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Send to Claude").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).padding(.top, 12)
                if let update {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Version \(update.version) is ready").font(.headline)
                        Button("Update") { openURL(URL(string: "itms-services://?action=download-manifest&url=\(Inbox.base)/app/manifest.plist")!) }
                            .buttonStyle(MainButton())
                        Text("Tap Install when iOS asks, then go to the Home Screen.").font(.footnote).foregroundStyle(.secondary)
                    }.card()
                }
                if !hintClosed { hint }
                if let problem {
                    Label(problem, systemImage: "wifi.exclamationmark").font(.subheadline).card()
                }
                if let items {
                    Text("Recently sent").font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 8)
                    if items.isEmpty { Text("Nothing yet. Share a screenshot to try it.").foregroundStyle(.secondary).card() }
                    ForEach(items) { row($0) }
                } else if problem == nil {
                    Text("Loading…").foregroundStyle(.secondary).card()
                }
                Text("Version \(Release.current) · \(checked)").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .padding(.horizontal, 20)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .refreshable { await refresh() }
        .task(id: phase) {
            guard phase == .active else { return }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .provisional])
            while !Task.isCancelled { await refresh(); try? await Task.sleep(for: .seconds(15)) }
        }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Put it first when you share").font(.headline)
            Text("1. Share anything, slide the app row to the end and tap More.\n2. Tap Edit, then + next to Send to Claude.\n3. Drag it to the top and tap Done.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button("Got it") { withAnimation(still ? nil : .default) { hintClosed = true } }
                .font(.subheadline.bold()).foregroundStyle(accent).frame(minHeight: 44)
        }.card()
    }

    private func row(_ i: Item) -> some View {
        let (word, icon, color): (String, String, Color) = switch (i.status, i.seen) {
        case ("failed", _): ("Failed", "exclamationmark.triangle.fill", bad)
        case (_, true): ("Seen by Claude", "checkmark.circle.fill", good)
        case ("queued", _): ("Preparing", "hourglass", .secondary)
        default: ("Waiting for Claude", "tray.full.fill", accent)
        }
        let kind = i.file.map { $0.hasPrefix("video") ? "Video" : "Picture" } ?? URL(string: i.url)?.host() ?? "Link"
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(i.author ?? kind.replacing("www.", with: "")).font(.headline).lineLimit(1)
                Spacer()
                Text(when(i.added)).font(.footnote).foregroundStyle(.secondary)
            }
            if let n = i.note, !n.isEmpty { Text(n).font(.subheadline) }
            Label(word, systemImage: icon).font(.footnote).foregroundStyle(color)
            if let e = i.error { Text(e).font(.footnote).foregroundStyle(.secondary) }
        }
        .card().accessibilityElement(children: .combine)
    }

    private func when(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        guard let d = f.date(from: s) else { return "" }
        return Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.day().month())
    }

    private func refresh() async {
        do { items = try await Inbox.items(); problem = nil } catch is CancellationError {} catch let e as URLError where e.code == .cancelled {} catch { problem = error.localizedDescription }
        do {
            update = try await Release.waiting()
            checked = update == nil ? "Up to date" : "Update ready"
        } catch { checked = "Couldn't check for updates" }
    }
}
