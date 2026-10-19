import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model
    @State private var name = "My IPTV"
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var kind: IPTVSource.Kind = .xtream
    @State private var playlistName = ""
    @State private var link = ""
    @State private var choosingFile = false
    @FocusState private var field: Field?

    private enum Field { case name, server, username, password, playlistName, link }

    /// iptv-org's public playlist of free, legally shared channels (about 10,000, by genre).
    static let freeChannels = "https://iptv-org.github.io/iptv/index.m3u"

    var body: some View {
        HStack(spacing: 0) {
            art
            form.frame(maxWidth: .infinity)
        }
        .ignoresSafeArea()
        .onAppear {
            // A subscription whose password went missing: fill in what's known.
            if let src = model.source, src.kind == .xtream, model.loginError != nil {
                name = src.name
                server = src.server
                username = src.username
            }
            field = server.isEmpty ? .server : .password
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.init(filenameExtension: "m3u") ?? .plainText, .init(filenameExtension: "m3u8") ?? .plainText, .plainText]) { result in
            if case .success(let url) = result { link = url.path }
        }
    }

    private var art: some View {
        ZStack(alignment: .bottomLeading) {
            ZStack {
                Color(hex: 0x10141C)
                RadialGradient(colors: [Theme.accent.opacity(0.55), .clear], center: UnitPoint(x: 0.25, y: 0.3), startRadius: 0, endRadius: 420)
                RadialGradient(colors: [Color(hex: 0xE0703A).opacity(0.45), .clear], center: UnitPoint(x: 0.8, y: 0.75), startRadius: 0, endRadius: 380)
                RadialGradient(colors: [Color(hex: 0x3A6FE0).opacity(0.35), .clear], center: UnitPoint(x: 0.6, y: 0.1), startRadius: 0, endRadius: 300)
            }
            LinearGradient(colors: [Theme.bg.opacity(0.92), Theme.bg.opacity(0.1)], startPoint: .bottom, endPoint: .center)
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                (Text("Antenna ") + Text("IPTV").foregroundStyle(Theme.accent))
                    .font(.system(size: 32, weight: .bold)).tracking(-0.6)
                Text("Live TV from your IPTV subscription, on a player that opens fast and stays open.")
                    .foregroundStyle(Color(hex: 0xC3CAD6))
                    .frame(maxWidth: 340, alignment: .leading)
            }
            .padding(40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var form: some View {
        let busy = model.phase == .connecting
        return VStack(alignment: .leading, spacing: 14) {
            Text(model.source == nil ? "Add your channels" : "Add a source")
                .font(.system(size: 24, weight: .bold)).tracking(-0.4)
            Picker("", selection: $kind) {
                Text("IPTV subscription").tag(IPTVSource.Kind.xtream)
                Text("Playlist link (M3U)").tag(IPTVSource.Kind.playlist)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(busy)

            if kind == .xtream {
                Text("Enter the Xtream Codes details your provider sent you.")
                    .foregroundStyle(Theme.muted)
                    .padding(.bottom, 4)
                input("Name", text: $name, field: .name, hint: "Only shown in the app.")
                input("Server URL", text: $server, field: .server, prompt: "http://provider.example:8080")
                input("Username", text: $username, field: .username)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Password").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
                    SecureField("", text: $password)
                        .textFieldStyle(.plain)
                        .focused($field, equals: .password)
                        .onSubmit(connect)
                        .modifier(FieldChrome(focused: field == .password))
                }
            } else {
                Text("Paste the link of an M3U playlist, or pick a file. Each source keeps its own channels and favorites; switch between them from the sidebar.")
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
                input("Name", text: $playlistName, field: .playlistName, prompt: "Free TV", hint: "Only shown in the app.")
                input("Playlist link", text: $link, field: .link, prompt: "https://example.com/playlist.m3u")
                HStack(spacing: 8) {
                    Button {
                        link = Self.freeChannels
                        if playlistName.isEmpty { playlistName = "Free TV (iptv-org)" }
                    } label: { Label("Free channels from iptv-org", systemImage: "sparkles") }
                    .buttonStyle(PillButtonStyle())
                    Button { choosingFile = true } label: { Label("Choose a file…", systemImage: "folder") }
                        .buttonStyle(PillButtonStyle())
                }
                .disabled(busy)
            }

            if let error = model.loginError, !busy {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(hex: 0xFF8A80))
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: connect) {
                Text(busy ? "Connecting…" : "Connect").frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(busy)
            .padding(.top, 4)

            if busy { StepList(steps: model.steps).padding(.top, 2) }

            if kind == .xtream {
                Label("Your password is saved in this Mac's Keychain, not in a file.", systemImage: "lock.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.faint)
            }

            if model.source != nil && !busy {
                Button("Cancel") { model.cancelAddSource() }
                    .buttonStyle(PillButtonStyle())
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(width: 380)
        .padding(32)
    }

    private func input(_ label: String, text: Binding<String>, field f: Field, prompt: String = "", hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
            TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($field, equals: f)
                .onSubmit { advance(from: f) }
                .modifier(FieldChrome(focused: field == f))
            if let hint { Text(hint).font(.system(size: 11.5)).foregroundStyle(Theme.faint) }
        }
    }

    private func advance(from f: Field) {
        switch f {
        case .name: field = .server
        case .server: field = .username
        case .username: field = .password
        case .password: connect()
        case .playlistName: field = .link
        case .link: connect()
        }
    }

    private func connect() {
        guard model.phase != .connecting else { return }
        if kind == .playlist {
            Task { await model.addPlaylist(name: playlistName, link: link) }
        } else {
            Task { await model.login(name: name, server: server, username: username, password: password) }
        }
    }
}

private struct FieldChrome: ViewModifier {
    let focused: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Theme.accent : Theme.lineStrong))
            .shadow(color: focused ? Theme.accent.opacity(0.18) : .clear, radius: 4)
    }
}
