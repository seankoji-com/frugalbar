import AppKit
import Vision
import SwiftUI
import Testing
import WebKit
@testable import QuotaBarCore
@testable import QuotaBarUI

@Suite("Muse portal connection controls")
@MainActor
struct MusePortalConnectionTests {
    @Test("the production Picker displays the restored selection and its loaded-list status")
    func restoredTeamPickerDisplaysSelectedTitle() async throws {
        let suite = "MusePortalConnectionTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(true, forKey: MusePortalSession.enabledKey)
        preferences.set("42", forKey: MusePortalSession.teamKey)
        let website = PickerWebsite()
        let session = MusePortalSession(preferences: preferences, website: website)
        let host = NSHostingView(rootView: MusePortalConnectionView(session: session))
        host.frame.size = NSSize(width: 800, height: 660)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.wantsLayer = true
        host.appearance = NSAppearance(named: .aqua)
        defer { window.close() }

        try await expectSelectedTitle("Saved selection (refresh teams for name)", in: host)
        #expect(website.requests == 0)
        await session.refreshTeams()
        try await expectSelectedTitle("Saved selection (absent from loaded teams)", in: host)
        #expect(session.selectedTeamID == "42")
        website.body = #"{"teams":[{"id":"42","name":"Fixture team"}]}"#
        await session.refreshTeams()
        try await expectSelectedTitle("Fixture team", in: host)
        #expect(session.selectedTeamID == "42")
    }

    private func expectSelectedTitle(_ expected: String, in host: NSView) async throws {
        // SwiftUI can draw a picker without an NSPopUpButton. Read the
        // closed control's rendered title on those systems.
        var titles: [String] = []
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            if let control = popup(in: host) {
                titles = [control.titleOfSelectedItem ?? ""]
                if control.indexOfSelectedItem >= 0 && titles == [expected] { return }
                continue
            }
            host.displayIfNeeded()
            let layer = try #require(host.layer)
            let context = try #require(CGContext(data: nil,
                width: Int(host.bounds.width * 2), height: Int(host.bounds.height * 2),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(NSColor.white.cgColor)
            context.scaleBy(x: 2, y: 2)
            context.fill(host.bounds)
            context.translateBy(x: 0, y: host.bounds.height)
            context.scaleBy(x: 1, y: -1)
            layer.render(in: context)
            let image = try #require(context.makeImage())
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            let lines = request.results ?? []
            guard let label = lines.first(where: {
                $0.topCandidates(1).first?.string.hasPrefix("Subscription team") == true
            }) else { continue }
            // Vision sometimes groups the adjacent refresh button with the title.
            titles = lines.filter { $0.boundingBox.minY <= label.boundingBox.midY &&
                $0.boundingBox.maxY >= label.boundingBox.midY }
                .compactMap { $0.topCandidates(1).first?.string }
            if titles.contains(where: { $0.contains(expected) }) { return }
        }
        Issue.record("Expected selected team '\(expected)', found \(titles)")
    }

    private func popup(in view: NSView) -> NSPopUpButton? {
        if let control = view as? NSPopUpButton { return control }
        return view.subviews.lazy.compactMap { popup(in: $0) }.first
    }
}

@MainActor
private final class PickerWebsite: MusePortalWebsite {
    var webView: WKWebView? { nil }
    var isAtPortal: Bool { true }
    var body = #"{"teams":[]}"#
    var requests = 0
    func open() {}
    func host() {}
    func waitUntilPortal(id: UUID, complete: @escaping @MainActor @Sendable (Bool) -> Void) { complete(true) }
    func cancelPortalWait(id: UUID) {}
    func stop() {}
    func clear() async {}
    func evaluate(email: String, plan: String, teamID: String,
                  complete: @escaping @MainActor @Sendable (String?) -> Void) {
        requests += 1
        complete(body)
    }
}
