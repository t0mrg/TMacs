import Foundation
import Testing
@testable import TMacsCore

/// Replays transcripts recorded from real tmux (see Tests/Fixtures/record.sh).
@Suite struct FixtureReplayTests {
    static func fixture(_ name: String) throws -> [UInt8] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).txt")
        return Array(try Data(contentsOf: url))
    }

    /// Parses in chunks of the given size, so every split point of the stream gets exercised.
    static func events(_ name: String, chunk: Int = .max) throws -> [ControlEvent] {
        let bytes = try fixture(name)
        var p = ControlParser()
        var out: [ControlEvent] = []
        var i = 0
        while i < bytes.count { out += p.feed(Array(bytes[i..<min(i + chunk, bytes.count)])); i += chunk }
        return out
    }

    static let names = ["split-and-close", "windows-lifecycle", "resize-storm", "binary-output", "sync-queries"]

    @Test(arguments: names)
    func noUnknownEventsAndChunkingDoesNotMatter(_ name: String) throws {
        let whole = try Self.events(name)
        #expect(!whole.isEmpty)
        #expect(!whole.contains { if case .unknown = $0 { true } else { false } }, "\(name) has unknown events")
        for chunk in [1, 2, 3, 7, 64] { #expect(try Self.events(name, chunk: chunk) == whole, "chunk \(chunk)") }
    }

    @Test func attachBlockIsFirstAndUnsolicited() throws {
        let first = try #require(try Self.events("sync-queries").first)
        guard case .reply(let r) = first else { Issue.record("first event is not a reply"); return }
        #expect(r.flags == 0 && r.lines.isEmpty)
    }

    @Test func splitAndCloseEndsWithTwoPanes() throws {
        var s = SessionState()
        for e in try Self.events("split-and-close") { s.apply(e) }
        let w = try #require(s.windows[WindowID(0)])
        #expect(w.paneIDs == [PaneID(0), PaneID(1)])
        #expect(w.activePane == PaneID(1))
        #expect(s.exited)
    }

    @Test func windowsLifecycleRenameAndCloseEvents() throws {
        let ev = try Self.events("windows-lifecycle")
        #expect(ev.contains(.windowRenamed(WindowID(1), name: "renamed")))
        #expect(ev.contains(.windowClose(WindowID(2))))
        var s = SessionState()
        for e in ev { s.apply(e) }
        #expect(s.windows[WindowID(2)] == nil)
        #expect(s.windows[WindowID(1)]?.name == "renamed")
        #expect(s.activeWindow == WindowID(0))
    }

    @Test func resizeStormEndsUnzoomedWithValidLayouts() throws {
        var s = SessionState()
        var layoutEvents = 0
        for e in try Self.events("resize-storm") {
            if case .layoutChange = e { layoutEvents += 1 }
            s.apply(e)
        }
        #expect(layoutEvents >= 8)
        let w = try #require(s.windows[WindowID(0)])
        #expect(!w.isZoomed)
        #expect(w.layout?.root.rect.cols == 80 && w.layout?.root.rect.rows == 24)
    }

    @Test func zoomShowsSinglePaneInVisibleLayout() throws {
        let zoomed = try Self.events("resize-storm").compactMap { e -> WindowState? in
            guard case .layoutChange(let w, let l, let v, let f) = e, f?.contains("Z") == true else { return nil }
            var s = SessionState(); s.apply(.layoutChange(w, layout: l, visibleLayout: v, flags: f)); return s.windows[w]
        }
        let z = try #require(zoomed.first)
        #expect(z.paneIDs.count == 2 && z.visibleLayout?.root.paneIDs.count == 1)
    }

    @Test func binaryOutputSurvivesDecoding() throws {
        let data = try Self.events("binary-output").flatMap { e -> [UInt8] in
            if case .output(_, let d) = e { d } else { [] }
        }
        let text = String(decoding: data, as: UTF8.self)
        #expect(data.contains(0x00), "NUL byte decoded from \\000")
        #expect(data.contains(0x1B), "ESC decoded from \\033")
        #expect(data.contains(0x5C), "backslash decoded from \\134")
        #expect(text.contains("red"))
    }

    @Test func syncQueryRepliesParse() throws {
        let replies = try Self.events("sync-queries").compactMap { e -> CommandReply? in
            if case .reply(let r) = e { r } else { nil }
        }
        let flagged = replies.filter { $0.flags == 1 }
        #expect(flagged.first?.lines == ["3.8"])
        #expect(try #require(TmuxVersion(parsing: flagged[0].lines[0])).isSupported)
        // The recorded query must match what production sends.
        #expect(WindowState.listFormat == "#{window_id}|#{window_index}|#{window_active}|#{window_flags}|#{pane_id}|#{window_layout}|#{window_visible_layout}|#{window_name}")
        let win = try #require(flagged.compactMap { $0.lines.first.flatMap { WindowState(listLine: $0) } }.first)
        #expect(win.id == WindowID(0) && win.activePane == PaneID(0) && win.paneIDs == [PaneID(0)])
        let errors = replies.filter { !$0.success }
        #expect(errors.count == 1, "the no-such-command error")
        #expect(errors[0].lines.first?.contains("unknown command") == true)
    }
}
