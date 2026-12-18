import Foundation
import Testing
import FCPXMLKit
@testable import ReelCore
@testable import ReelUI

/// Customers in the app: a template from the reel, songs dropped join the library, choosing one applies it.
@MainActor @Suite struct CustomerProjectTests {
    func project() -> (ReelProject, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reelprep-customers-\(UUID())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = ReelProject()
        p.defaults = UserDefaults(suiteName: "ReelPrepTests-\(UUID().uuidString)")!
        p.projectsFolder = nil
        p.customerStore = CustomerStore(folder: folder.appendingPathComponent("Customers"))
        return (p, folder)
    }

    func file(_ name: String, in folder: URL) -> URL {
        let u = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: u.path, contents: Data())
        return u
    }

    @Test func droppedSongsJoinTheCustomersLibrary() {
        let (p, folder) = project()
        defer { try? FileManager.default.removeItem(at: folder) }
        p.settings.maxLength = 15
        let c = p.newCustomer(named: "  Acme  ")
        #expect(c.name == "Acme")
        #expect(p.customer?.settings.maxLength == 15)
        let a = file("a.m4a", in: folder), b = file("b.mp3", in: folder)
        p.add([a])
        p.add([b])
        #expect(p.customer?.songs.map(\.path) == [a.path, b.path])
        // Saved: a project opened afresh finds the customer with its songs.
        let q = ReelProject()
        q.defaults = p.defaults
        q.customerStore = p.customerStore
        #expect(q.customers.first?.songs.count == 2)
    }

    @Test func choosingACustomerAppliesTheirSettingsButKeepsTheSongStart() {
        let (p, folder) = project()
        defer { try? FileManager.default.removeItem(at: folder) }
        p.settings.maxLength = 20
        p.settings.beatsPerCut = 2
        let c = p.newCustomer(named: "Acme")
        p.selectCustomer(nil)
        p.settings.maxLength = nil
        p.settings.beatsPerCut = 4
        p.settings.songStartBeat = 7
        p.selectCustomer(c.id)
        #expect(p.settings.maxLength == 20)
        #expect(p.settings.beatsPerCut == 2)
        #expect(p.settings.songStartBeat == 7)
        p.deleteCustomer()
        #expect(p.customers.isEmpty && p.customer == nil)
    }
}
