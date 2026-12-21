import SwiftUI
import MultipeerConnectivity

/// AirDrop-style lobby: your player sits in the middle of a radar, nearby
/// friends pop up around it, tap one to play. No host/join step, no codes.
struct NearbyLobbyView: View {
    let service: NearbyService
    /// Called once both phones have agreed on the match.
    let onStart: (NetStart) -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var showPaywall = false
    @State private var premiumNote = false
    @State private var started = false
    /// Debug autoplay (`-qaNearbyAuto`): which player gets the next invitation.
    @State private var qaAttempt = 0

    private var accent: Color { settings.theme.palette.accent.color }

    var body: some View {
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))

            VStack(spacing: 0) {
                header
                Spacer(minLength: 8)
                radar
                Spacer(minLength: 8)
                statusArea
                    .padding(.horizontal, 22)
                footer
                    .padding(.horizontal, 22)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
            }

            if let peer = service.incoming {
                invitationCard(peer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.smooth(duration: 0.4), value: service.peers)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: service.incoming)
        .animation(.smooth(duration: 0.3), value: service.status)
        .onAppear {
            service.startProvider = { [settings] guest in
                NetStart(setup: settings.setup, hostTeam: service.team, guestTeam: guest,
                         theme: settings.theme, ball: settings.ballStyle)
            }
            service.start()
        }
        .onChange(of: service.peers) { _, _ in
            if QA.nearbyAuto, service.premium, service.status == .searching { qaInviteNext() }
        }
        .onChange(of: service.status) { _, status in
            // Debug autoplay: keep inviting until a phone accepts.
            guard QA.nearbyAuto, service.premium else { return }
            if status == .searching {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if service.status == .searching { qaInviteNext() }
                }
            } else if case .inviting(let invited) = status {
                // A player that is no longer there (a stale advertisement) never answers:
                // give up on it soon and try the next one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    if service.status == .inviting(invited) { service.cancelInvite() }
                }
            }
        }
        .onChange(of: service.incoming) { _, peer in
            if QA.nearbyAuto, peer != nil { service.respond(accept: true) }
        }
        .onChange(of: service.matchStart) { _, start in
            guard let start, !started else { return }
            started = true
            onStart(start)
        }
        .onDisappear {
            if !started { service.stop() }
        }
        .sheet(isPresented: $showPaywall) { PaywallView() }
        .presentationBackground(.black)
    }

    /// Debug autoplay: invites the players found in turn, so one that never answers cannot block the rest.
    private func qaInviteNext() {
        let peers = service.peers
        guard !peers.isEmpty else { return }
        let peer = peers[qaAttempt % peers.count]
        qaAttempt += 1
        service.invite(peer)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Play Nearby")
                    .font(.system(size: 34, weight: .black, design: .rounded))
                Text("Two devices. No internet needed.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.glassIcon(size: 40))
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
    }

    // MARK: Radar

    private var radar: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let orbit = size * 0.36
            ZStack {
                RadarPulse(color: accent, active: service.status == .searching && !reduceMotion)
                    .frame(width: size, height: size)
                    .position(center)

                // You.
                VStack(spacing: 6) {
                    PaddleView(team: service.team, size: 74)
                        .shadow(color: service.team.primary.color.opacity(0.6), radius: 16)
                    Text("You")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .position(center)

                // Friends around you.
                ForEach(Array(service.peers.enumerated()), id: \.element.id) { index, peer in
                    let angle = Self.angle(for: index, count: service.peers.count)
                    peerBubble(peer)
                        .position(x: center.x + cos(angle) * orbit, y: center.y + sin(angle) * orbit)
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
        }
        .frame(maxHeight: 380)
    }

    private static func angle(for index: Int, count: Int) -> Double {
        // First friend straight above you, then spread evenly.
        let start = -Double.pi / 2
        return start + Double(index) * (2 * .pi / Double(max(count, 1)))
    }

    private func peerBubble(_ peer: NearbyPeer) -> some View {
        let isInviting = service.status == .inviting(peer.peerID)
        return Button {
            tap(peer)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    PaddleView(team: peer.team, size: 62)
                    if isInviting {
                        Circle()
                            .trim(from: 0, to: 0.7)
                            .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .frame(width: 76, height: 76)
                            .rotationEffect(.degrees(isInviting ? 360 : 0))
                            .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: isInviting)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if peer.premium { LockBadge().offset(x: 4, y: -2) }
                }
                Text(peer.team.name)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .liquidGlass()
            }
            .frame(width: 110)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(service.status != .searching && !isInviting)
        .accessibilityLabel("Play with \(peer.team.name)")
    }

    private func tap(_ peer: NearbyPeer) {
        if service.status == .inviting(peer.peerID) {
            service.cancelInvite()
            return
        }
        guard service.canPlay(with: peer) else {
            withAnimation(.smooth) { premiumNote = true }
            Haptics.shared.lose()
            return
        }
        Haptics.shared.tick()
        service.invite(peer)
    }

    // MARK: Status

    @ViewBuilder
    private var statusArea: some View {
        VStack(spacing: 12) {
            if service.needsPermission {
                infoCard(symbol: "wifi.exclamationmark", title: "Allow Local Network",
                         text: "Air Football needs Local Network access to find nearby players.",
                         action: ("Open Settings", { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }))
            } else if premiumNote {
                infoCard(symbol: "crown.fill", title: "One of you needs Premium",
                         text: "Nearby play is hosted by a Premium player. Friends can always join you for free.",
                         action: ("Unlock Premium", { showPaywall = true }))
            }

            Group {
                switch service.status {
                case .idle, .searching:
                    statusLine(service.peers.isEmpty ? "Looking for nearby players…" : "Tap a player to start a match",
                               spinning: service.peers.isEmpty)
                case .inviting(let peerID):
                    let name = service.peers.first { $0.peerID == peerID }?.team.name ?? "your friend"
                    statusLine("Waiting for \(name) to accept…", spinning: true)
                case .connecting(let name):
                    statusLine("Connecting to \(name)…", spinning: true)
                case .connected:
                    statusLine("Connected! Starting the match…", spinning: true)
                case .failed(let message):
                    VStack(spacing: 10) {
                        Text(message).font(.subheadline.weight(.semibold))
                        Button("Try Again") { service.stop(); service.start() }
                            .buttonStyle(.liquid(tint: accent, prominent: true, compact: true))
                    }
                }
            }
            .frame(minHeight: 44)

            if let notice = service.notice {
                Text(notice)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
    }

    private func statusLine(_ text: String, spinning: Bool) -> some View {
        HStack(spacing: 10) {
            if spinning { ProgressView().tint(.white) }
            Text(text)
                .font(.headline)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .liquidGlass()
    }

    private func infoCard(symbol: String, title: String, text: String, action: (String, () -> Void)) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.bold))
                .foregroundStyle(PremiumColors.gradient)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.bold))
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(action.0, action: action.1)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PremiumColors.gold)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 8) {
            if service.premium {
                Label("You host: \(settings.setup.mode.title) · \(settings.theme.title)", systemImage: "crown.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PremiumColors.gold)
            }
            Text("Your friend opens Air Football → Kick Off → Nearby. Keep Wi‑Fi and Bluetooth switched on. No network or internet needed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Invitation

    private func invitationCard(_ peer: NearbyPeer) -> some View {
        VStack {
            Spacer()
            VStack(spacing: 16) {
                HStack(spacing: 14) {
                    PaddleView(team: peer.team, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(peer.team.name).font(.title3.weight(.heavy)).lineLimit(1)
                        Text("wants to play").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundStyle(accent)
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                }
                HStack(spacing: 12) {
                    Button { service.respond(accept: false) } label: { Text("Not now") }
                        .buttonStyle(.liquid)
                    Button {
                        Haptics.shared.tick()
                        service.respond(accept: true)
                    } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(.liquid(tint: accent, prominent: true))
                }
            }
            .padding(20)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 10)
            .padding(16)
        }
        .background(Color.black.opacity(0.35).ignoresSafeArea().onTapGesture {})
    }
}

/// Expanding rings, like a radar sweep.
private struct RadarPulse: View {
    let color: Color
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / FrameRate.menuEffects, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let maxR = min(size.width, size.height) / 2
                // Static guide rings.
                for f in [0.36, 0.72] {
                    let r = maxR * f
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                               with: .color(.white.opacity(0.08)), lineWidth: 1)
                }
                guard active else { return }
                for i in 0..<3 {
                    let p = ((t / 2.4) + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    let r = maxR * (0.15 + 0.85 * p)
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                               with: .color(color.opacity(0.55 * (1 - p))), lineWidth: 2)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
