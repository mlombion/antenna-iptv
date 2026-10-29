import SwiftUI

struct PhoneLoginView: View {
    @Environment(AppModel.self) private var model
    @State private var name = "My IPTV"
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var kind: IPTVSource.Kind = .xtream
    @State private var playlistName = ""
    @State private var link = ""
    @FocusState private var field: Field?
    @State private var twoPages = false

    private enum Field { case name, server, username, password, playlistName, link }

    /// iptv-org's public playlist of free, legally shared channels.
    private static let freeChannels = "https://iptv-org.github.io/iptv/index.m3u"

    private var busy: Bool { model.phase == .connecting }

    var body: some View {
        Group {
            if twoPages {
                // Open or half-folded Duo: the welcome on the left page, the form on the right, so the fold
                // never runs through a field or the Connect button.
                TwoPages {
                    intro
                        .frame(maxWidth: 360, alignment: .leading)
                        .padding(.leftPage)
                        .padding(.leading, 22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } right: {
                    GeometryReader { page in
                        ScrollView {
                            form
                                .padding(.rightPage)
                                .padding(.vertical, 12)
                                .frame(maxWidth: 420)
                                .frame(maxWidth: .infinity, minHeight: page.size.height)
                        }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        intro
                            .padding(.top, 40)
                            .padding(.bottom, 8)
                        form
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        // Judge the screen's shape without the keyboard: on the open Duo it takes about half the height, which
        // would flip to the one-column layout and drop the field being typed in.
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { twoPages = DuoPosture.of(geo.size) == .open }
                    .onChange(of: geo.size) { _, size in twoPages = DuoPosture.of(size) == .open }
            }
            .ignoresSafeArea(.keyboard)
        )
        .scrollDismissesKeyboard(.interactively)
        .background(
            ZStack {
                Theme.bg
                RadialGradient(colors: [Theme.accent.opacity(0.28), .clear], center: .topLeading, startRadius: 0, endRadius: 420)
                RadialGradient(colors: [Color(hex: 0xE0703A).opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 360)
            }
            .ignoresSafeArea()
        )
        .devDuoFrame()
        .onAppear {
            // A subscription whose password went missing: fill in what's known.
            if let src = model.source, src.kind == .xtream, model.loginError != nil {
                name = src.name
                server = src.server
                username = src.username
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Theme.accent)
            (Text("Antenna ") + Text("IPTV").foregroundStyle(Theme.accent))
                .font(.system(size: 30, weight: .bold))
            Text(model.source == nil ? "Add your channels: an IPTV subscription or a playlist link." : "Add another source. Switch between them in Settings.")
                .foregroundStyle(Theme.muted)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("", selection: $kind) {
                Text("Subscription").tag(IPTVSource.Kind.xtream)
                Text("Playlist link").tag(IPTVSource.Kind.playlist)
            }
            .pickerStyle(.segmented)
            .disabled(busy)

            if kind == .xtream {
                input("Name", text: $name, field: .name, hint: "Only shown in the app.")
                input("Server URL", text: $server, field: .server, prompt: "http://provider.example:8080", keyboard: .URL)
                input("Username", text: $username, field: .username)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Password").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                    SecureField("", text: $password)
                        .textContentType(.password)
                        .focused($field, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(connect)
                        .modifier(PhoneFieldChrome(focused: field == .password))
                }
            } else {
                input("Name", text: $playlistName, field: .playlistName, prompt: "Free TV", hint: "Only shown in the app.")
                input("Playlist link (M3U)", text: $link, field: .link, prompt: "https://example.com/playlist.m3u", keyboard: .URL)
                Button {
                    link = Self.freeChannels
                    if playlistName.isEmpty { playlistName = "Free TV (iptv-org)" }
                } label: { Label("Free channels from iptv-org", systemImage: "sparkles").font(.system(size: 14, weight: .medium)) }
                .disabled(busy)
            }

            if let error = model.loginError, !busy {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(hex: 0xFF8A80))
                    .font(.system(size: 13))
            }

            Button(action: connect) {
                Text(busy ? "Connecting…" : "Connect")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(Theme.accentInk)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(busy)

            if busy { StepList(steps: model.steps) }

            if kind == .xtream {
                Label("Your password is saved in this phone's Keychain.", systemImage: "lock.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
            }

            if model.source != nil && !busy {
                Button("Cancel") { model.cancelAddSource() }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func input(_ label: String, text: Binding<String>, field f: Field, prompt: String = "",
                       hint: String? = nil, keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
            TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.faint))
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($field, equals: f)
                .submitLabel(.next)
                .onSubmit { advance(from: f) }
                .modifier(PhoneFieldChrome(focused: field == f))
            if let hint { Text(hint).font(.system(size: 12)).foregroundStyle(Theme.faint) }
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
        field = nil
        if kind == .playlist {
            Task { await model.addPlaylist(name: playlistName, link: link) }
        } else {
            Task { await model.login(name: name, server: server, username: username, password: password) }
        }
    }
}

private struct PhoneFieldChrome: ViewModifier {
    let focused: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Theme.accent : Theme.lineStrong))
    }
}
