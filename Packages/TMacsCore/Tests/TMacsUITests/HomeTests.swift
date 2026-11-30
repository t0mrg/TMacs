import AppKit
import Foundation
import SwiftUI
import Testing
import TMacsCore
@testable import TMacsUI

@MainActor
@Suite struct HomeTests {
    private func makeModel(config: String) throws -> (AppModel, String) {
        let dir = NSTemporaryDirectory() + "tmacs-home-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try config.write(toFile: dir + "/config", atomically: true, encoding: .utf8)
        let env = ["TMACS_SSH_CONFIG": dir + "/config", "TMACS_SUPPORT_DIR": dir + "/support", "TMACS_CONTROL_DIR": dir + "/cm"]
        return (AppModel(environment: env), dir)
    }

    private let config = """
    Host alpha
        HostName alpha.example.com
        User ann
    Host beta
        HostName 10.0.0.2
        Port 2200
    Host *
        ServerAliveInterval 30
    """

    @Test func listsSearchesAndSortsHosts() throws {
        let (m, _) = try makeModel(config: config)
        #expect(m.hosts.map(\.alias) == ["alpha", "beta"])
        #expect(m.filteredHosts("ann").map(\.alias) == ["alpha"])
        #expect(m.filteredHosts("10.0").map(\.alias) == ["beta"])
        #expect(m.filteredHosts("zzz").isEmpty)
        m.toggleFavorite("beta")
        #expect(m.filteredHosts("").map(\.alias) == ["beta", "alpha"])
        m.markConnected("alpha")
        m.toggleFavorite("beta")   // unfavourite: recently used wins over alphabetical
        #expect(m.filteredHosts("").map(\.alias) == ["alpha", "beta"])
    }

    @Test func addRenameDeleteKeepMetadataAndForeignHosts() throws {
        let (m, dir) = try makeModel(config: config)
        try m.save(SSHHostEntry(alias: "gamma", hostName: "g.example.com", user: "gus"), replacing: nil)
        #expect(m.entry("gamma")?.isManaged == true)
        m.toggleFavorite("gamma")
        #expect(throws: AppModel.SaveError.self) { try m.save(SSHHostEntry(alias: "alpha", hostName: "x"), replacing: nil) }
        #expect(throws: SSHConfigError.self) { try m.save(SSHHostEntry(alias: "alpha", hostName: "x"), replacing: "alpha") }   // not ours
        try m.save(SSHHostEntry(alias: "gamma2", hostName: "g.example.com", user: "gus"), replacing: "gamma")
        #expect(m.entry("gamma") == nil && m.meta("gamma2").isFavorite)
        try m.delete("gamma2")
        #expect(m.hosts.map(\.alias) == ["alpha", "beta"])
        let text = try String(contentsOfFile: dir + "/config", encoding: .utf8)
        #expect(text.hasPrefix(config))
    }

    @Test func rendersHomeScreen() throws {
        let (m, _) = try makeModel(config: config)
        m.toggleFavorite("alpha"); m.markConnected("alpha")
        try m.save(SSHHostEntry(alias: "gamma", hostName: "g.example.com"), replacing: nil)
        // ImageRenderer cannot draw AppKit-backed controls (text fields, scroll views), so render the cards directly.
        let cards = HStack(spacing: 14) {
            ForEach(m.filteredHosts("")) { h in HostCard(host: h, meta: m.meta(h.alias), onConnect: {}, onFavorite: {}).frame(width: 240) }
        }.padding(16)
        let view = cards.background(Color(nsColor: .windowBackgroundColor))
        let r = ImageRenderer(content: view)
        r.scale = 2
        let image = try #require(r.nsImage)
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMACS_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: dir.appendingPathComponent("home.png"))
        }
        #expect(image.size.width > 0)
    }
}
