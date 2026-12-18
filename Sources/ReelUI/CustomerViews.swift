import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ReelCore
import ReelMedia

/// The customer row under the library: pick who the reel is for (their logo, settings and music come with them),
/// make a customer from this reel, the next song in their rotation, and their music library.
struct CustomerBar: View {
    @Bindable var project: ReelProject
    @State private var showLibrary = false
    @State private var askNew = false
    @State private var askRename = false
    @State private var confirmDelete = false
    @State private var name = ""

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.crop.square").foregroundStyle(.secondary)
            Menu {
                Toggle("No Customer", isOn: Binding(get: { project.customerID == nil },
                                                    set: { if $0 { project.selectCustomer(nil) } }))
                if !project.customers.isEmpty { Divider() }
                ForEach(project.customers) { c in
                    Toggle(c.name, isOn: Binding(get: { project.customerID == c.id },
                                                 set: { if $0 { project.selectCustomer(c.id) } }))
                }
                Divider()
                Button("New Customer from This Reel…") { name = ""; askNew = true }
                if let c = project.customer {
                    Button("Save This Reel's Logo and Settings for \(c.name)") { project.updateCustomerFromReel() }
                    Button("Rename \(c.name)…") { name = c.name; askRename = true }
                    Button("Delete \(c.name)…") { confirmDelete = true }
                }
            } label: {
                Text(project.customer?.name ?? "No customer").lineLimit(1)
            }
            .help("Who the reel is for: choosing a customer puts on their logo, settings and format, and a song from "
                  + "their music library. Clear All then starts their next reel with the next song.")
            if let c = project.customer {
                Button { project.playNextSong() } label: { Image(systemName: "forward.end.fill") }
                    .buttonStyle(.borderless)
                    .disabled(c.songs.count < 2)
                    .help("Next song in \(c.name)'s rotation")
                Button { showLibrary = true } label: { Image(systemName: "music.note.list") }
                    .buttonStyle(.borderless)
                    .help("\(c.name)'s music library: the songs used before, how often and when; add songs or pick one")
            }
        }
        .padding(.horizontal, 8).padding(.top, 6)
        .alert("New customer", isPresented: $askNew) {
            TextField("Name", text: $name)
            Button("Create") {
                if !name.trimmingCharacters(in: .whitespaces).isEmpty { project.newCustomer(named: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves this reel's logo, settings, format and song as the customer's template.")
        }
        .alert("Rename customer", isPresented: $askRename) {
            TextField("Name", text: $name)
            Button("Rename") { project.renameCustomer(name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(project.customer?.name ?? "the customer")?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { project.deleteCustomer() }
        } message: {
            Text("Their template and music library go to the Trash. The reel and your files are not touched.")
        }
        .sheet(isPresented: $showLibrary) { CustomerLibraryView(project: project) }
    }
}

/// A customer's music library: every song used or added, how often and when it was last used, where it starts,
/// and which one is next in the rotation.
struct CustomerLibraryView: View {
    @Bindable var project: ReelProject
    @Environment(\.dismiss) private var dismiss
    @State private var dropTargeted = false

    var body: some View {
        let songs = project.customer?.songs ?? []
        let next = project.customer?.nextSong(after: project.songURL?.path) { FileManager.default.fileExists(atPath: $0) }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(project.customer?.name ?? "Customer"): music").font(.headline)
                Spacer()
                Button("Add Songs…") { addSongs() }
            }
            .padding(12)
            Divider()
            if songs.isEmpty {
                Text("No songs yet. Add some, or drop a song on the window while working for this customer.")
                    .foregroundStyle(.secondary).padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                List(songs) { s in row(s, isNext: next?.path == s.path) }
            }
            Divider()
            HStack(alignment: .top) {
                Text("Rotation: songs never used come first, then the one used longest ago. A song counts as used when "
                     + "the reel is exported, and keeps where it started.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 600, height: 440)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .padding(4).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task { @MainActor in project.addToCustomerLibrary(await urls(from: providers)) }
            return true
        }
    }

    func row(_ s: CustomerSong, isNext: Bool) -> some View {
        let current = project.songURL?.path == s.path
        let missing = !FileManager.default.fileExists(atPath: s.path)
        return HStack(spacing: 8) {
            Image(systemName: current ? "speaker.wave.2.fill" : "music.note")
                .foregroundStyle(current ? Color.accentColor : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name).lineLimit(1).truncationMode(.middle)
                Text(detail(s, missing: missing)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isNext && !current {
                Text("Next").font(.caption2.bold())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.2)))
            }
            Button(current ? "In Use" : "Use") { project.useSong(s) }
                .disabled(current || missing)
            Button { project.removeFromCustomerLibrary(s.path) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Remove from the library (the file stays where it is)")
        }
        .opacity(missing ? 0.5 : 1)
        .padding(.vertical, 2)
    }

    func detail(_ s: CustomerSong, missing: Bool) -> String {
        if missing { return "File not found: \(s.path)" }
        var parts: [String] = []
        if let d = s.lastUsed {
            parts.append("Used \(s.timesUsed)×, last \(d.formatted(date: .abbreviated, time: .omitted))")
        } else {
            parts.append("Not used yet")
        }
        if let b = s.startBeat { parts.append("starts at beat \(b + 1)") }
        return parts.joined(separator: " · ")
    }

    func addSongs() {
        let p = NSOpenPanel()
        p.allowedContentTypes = MediaTypes.audio.compactMap { UTType(filenameExtension: $0) }
        p.allowsMultipleSelection = true
        p.message = "Songs for \(project.customer?.name ?? "the customer")"
        if p.runModal() == .OK { project.addToCustomerLibrary(p.urls) }
    }
}
