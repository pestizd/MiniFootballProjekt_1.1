import Foundation
@preconcurrency import MultipeerConnectivity
import Observation
import UIKit

/// A player found nearby.
struct NearbyPeer: Identifiable, Equatable {
    let peerID: MCPeerID
    var team: TeamStyle
    var premium: Bool
    var token: String
    var id: MCPeerID { peerID }
}

/// Finds nearby phones and connects to one, fully offline: discovery over
/// Bluetooth, data over peer-to-peer Wi-Fi (Multipeer Connectivity). Every
/// phone in the lobby advertises and browses at the same time, so there is
/// no "host" or "join" step: tap a player, they accept, you play. The
/// Premium player hosts the match (Nearby needs Premium on one phone).
@MainActor
@Observable
final class NearbyService: NSObject {
    static let serviceType = "airfootball"

    enum Status: Equatable {
        case idle
        case searching
        case inviting(MCPeerID)
        case connecting(String)
        case connected
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var peers: [NearbyPeer] = []
    /// An invitation waiting for this player to accept or decline.
    private(set) var incoming: NearbyPeer?
    private(set) var isHost = false
    private(set) var remoteTeam: TeamStyle?
    /// Set once both phones agree on the match: the lobby then starts it.
    private(set) var matchStart: NetStart?
    /// Local Network access was denied (Settings › Air Football).
    private(set) var needsPermission = false
    /// A short note shown in the lobby, e.g. "Royal Stripes declined".
    var notice: String?

    let team: TeamStyle
    let premium: Bool

    /// Builds the match the host offers (from the host's own settings).
    @ObservationIgnored var startProvider: ((TeamStyle) -> NetStart)?
    @ObservationIgnored var onDisconnect: (() -> Void)? {
        didSet {
            // The other phone dropped between the lobby and the match (nobody was listening yet):
            // tell the match as soon as it listens, once it has finished setting itself up.
            guard onDisconnect != nil, missedDisconnect else { return }
            missedDisconnect = false
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onDisconnect?() }
            }
        }
    }
    /// The peer of an agreed match dropped while `onDisconnect` was not set.
    @ObservationIgnored private var missedDisconnect = false

    /// The real-time link of the match (binary packets). Safe to use from any thread.
    @ObservationIgnored nonisolated let realtime = RealtimeChannel()

    @ObservationIgnored private let myPeer: MCPeerID
    @ObservationIgnored private let token = UUID().uuidString
    @ObservationIgnored private var session: MCSession
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser
    @ObservationIgnored private var browser: MCNearbyServiceBrowser
    @ObservationIgnored private var invitationHandler: ((Bool, MCSession?) -> Void)?
    @ObservationIgnored private var handler: ((NetMessage) -> Void)?
    @ObservationIgnored private var queued: [NetMessage] = []
    @ObservationIgnored private var connectedPeer: MCPeerID?
    @ObservationIgnored private let encoder = JSONEncoder()
    /// What the other phone said about itself (`.caps`, sent before `.hello`). nil from an old build.
    @ObservationIgnored private var remoteCaps: NetCaps?
    /// Both players tapped each other and this phone accepted: the peer whose "no" to our own
    /// invitation is still to come and means nothing.
    @ObservationIgnored private var expectedDecline: MCPeerID?
    /// Tells one "Connecting ..." apart from the next (for its time limit), and one invitation card.
    @ObservationIgnored private var connectingSerial = 0
    @ObservationIgnored private var incomingSerial = 0
    /// How long an invitation stays open, on both phones.
    private static let invitationTimeout: TimeInterval = 30
    /// How long "Connecting ..." may last before the lobby gives up.
    private static let connectingTimeout: TimeInterval = 20

    /// Shown on both phones when their builds cannot play together.
    static let updateMessage = "Update Air Football on both phones to play Nearby."

    init(team: TeamStyle, premium: Bool) {
        self.team = team
        self.premium = premium
        // MultipeerConnectivity raises an exception (which Swift cannot catch) for a display name
        // over 63 UTF-8 bytes and for a discovery value over about 250 bytes: both are measured here.
        myPeer = MCPeerID(displayName: Self.peerName(team.name))
        session = MCSession(peer: myPeer, securityIdentity: nil, encryptionPreference: .none)
        var info = ["p": premium ? "1" : "0", "k": token, "v": String(NetProtocolVersion.current)]
        if let teamJSON = Self.discoveryTeam(team) { info["t"] = teamJSON }
        advertiser = MCNearbyServiceAdvertiser(peer: myPeer, discoveryInfo: info, serviceType: Self.serviceType)
        browser = MCNearbyServiceBrowser(peer: myPeer, serviceType: Self.serviceType)
        super.init()
        session.delegate = self
        advertiser.delegate = self
        browser.delegate = self
    }

    /// The longest display name MultipeerConnectivity accepts, in UTF-8 bytes.
    private static let maxPeerNameBytes = 63
    /// The team in the advertisement stays below this many UTF-8 bytes (the limit is about 250).
    private static let maxDiscoveryTeamBytes = 240

    /// `text` cut to whole characters that fit into `bytes` UTF-8 bytes.
    private static func clipped(_ text: String, toBytes bytes: Int) -> String {
        var result = text
        while result.utf8.count > bytes, !result.isEmpty { result.removeLast() }
        return result
    }

    /// A display name MultipeerConnectivity accepts: not empty, at most 63 UTF-8 bytes.
    static func peerName(_ name: String) -> String {
        let clippedName = clipped(name.trimmingCharacters(in: .whitespacesAndNewlines), toBytes: maxPeerNameBytes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clippedName.isEmpty || clippedName.utf8.count > maxPeerNameBytes ? "Player" : clippedName
    }

    /// The team as it is advertised to phones in the lobby: the same JSON as ever, with the colours
    /// rounded and the name shortened until it fits. nil when it cannot fit: the lobby of the other
    /// phone then shows a default kit, and the real team still arrives with the invitation.
    static func discoveryTeam(_ team: TeamStyle) -> String? {
        func short(_ c: RGBA) -> RGBA {
            func r(_ v: Double) -> Double { v.isFinite ? (min(max(v, 0), 1) * 1000).rounded() / 1000 : 0 }
            return RGBA(r(c.r), r(c.g), r(c.b), r(c.a))
        }
        var copy = team
        copy.primary = short(team.primary)
        copy.secondary = short(team.secondary)
        let encoder = JSONEncoder()
        while true {
            guard let data = try? encoder.encode(copy), let text = String(data: data, encoding: .utf8) else { return nil }
            if text.utf8.count <= maxDiscoveryTeamBytes { return text }
            guard !copy.name.isEmpty else { return nil }
            copy.name.removeLast()
        }
    }

    // MARK: - Lobby

    func start() {
        guard status == .idle || isFailed else { return }
        status = .searching
        needsPermission = false
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
    }

    private var isFailed: Bool { if case .failed = status { return true } else { return false } }

    private func stopDiscovery() {
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
    }

    /// Leaves the lobby or the match and forgets the connection.
    func stop() {
        stopDiscovery()
        invitationHandler?(false, nil)
        invitationHandler = nil
        realtime.stop()
        missedDisconnect = false
        connectedPeer = nil
        remoteCaps = nil
        expectedDecline = nil
        connectingSerial += 1
        incomingSerial += 1
        session.disconnect()
        status = .idle
        peers = []
        incoming = nil
    }

    /// "Connecting to ..." with a limit: a connection that never comes up must not hold the lobby.
    private func beginConnecting(_ name: String, timeout: TimeInterval? = nil) {
        let timeout = timeout ?? Self.connectingTimeout
        status = .connecting(name)
        connectingSerial += 1
        let serial = connectingSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.connectingSerial == serial, case .connecting = self.status else { return }
                self.expectedDecline = nil
                self.session.disconnect()
                self.status = .failed("Couldn't connect. Try again.")
            }
        }
    }

    /// An invitation card does not outlive the invitation: the sender gives up after the same time.
    private func showIncoming(_ peer: NearbyPeer, handler: @escaping (Bool, MCSession?) -> Void) {
        incoming = peer
        invitationHandler = handler
        incomingSerial += 1
        let serial = incomingSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.invitationTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.incomingSerial == serial, self.incoming != nil else { return }
                self.respond(accept: false)
            }
        }
    }

    /// This phone's native pitch aspect (height / width of the playing area when the pitch fills the
    /// screen), from the same margins the scene and the HUD use.
    static var nativePitchAspect: Double {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        let window = windows.first(where: \.isKeyWindow) ?? windows.first
        let size = window?.bounds.size ?? scenes.first?.screen.bounds.size ?? CGSize(width: 390, height: 844)
        let insets = WindowInsets.current
        let width = size.width - 2 * PitchLayout.sideMargin
        let height = size.height - PitchLayout.topMargin(safeTop: insets.top)
            - PitchLayout.bottomMargin(safeBottom: insets.bottom)
        guard width > 1, height > 1 else { return 2 }
        return Double(height / width)
    }

    /// The pitch both phones lay out: the squatter of the two native pitches, inside the allowed range.
    static func sharedPitchAspect(_ a: Double, _ b: Double) -> Double {
        let lower = min(a.isFinite ? a : NetTuning.maxPitchAspect, b.isFinite ? b : NetTuning.maxPitchAspect)
        return min(max(lower, NetTuning.minPitchAspect), NetTuning.maxPitchAspect)
    }

    /// Can these two phones play? One of them needs Premium to host.
    func canPlay(with peer: NearbyPeer) -> Bool { premium || peer.premium }

    func invite(_ peer: NearbyPeer) {
        guard canPlay(with: peer) else { return }
        notice = nil
        // The inviter hosts if they have Premium; otherwise the other phone hosts.
        isHost = premium
        remoteTeam = peer.team
        status = .inviting(peer.peerID)
        let context = try? encoder.encode(NetInvite(team: team, premium: premium, token: token))
        browser.invitePeer(peer.peerID, to: session, withContext: context, timeout: Self.invitationTimeout)
    }

    func cancelInvite() {
        session.disconnect()
        status = .searching
    }

    func respond(accept: Bool) {
        guard let peer = incoming else { return }
        incoming = nil
        incomingSerial += 1
        if accept {
            isHost = !peer.premium
            remoteTeam = peer.team
            beginConnecting(peer.team.name)
            invitationHandler?(true, session)
        } else {
            invitationHandler?(false, nil)
        }
        invitationHandler = nil
    }

    // MARK: - Messages

    func send(_ message: NetMessage, reliable: Bool) {
        guard let peer = connectedPeer, let data = try? encoder.encode(message) else { return }
        try? session.send(data, toPeers: [peer], with: reliable ? .reliable : .unreliable)
    }

    /// Routes incoming match messages to `handler`, delivering any that
    /// arrived before it was set.
    func setHandler(_ handler: @escaping (NetMessage) -> Void) {
        self.handler = handler
        let pending = queued
        queued.removeAll()
        pending.forEach(handler)
    }

    private func receive(_ message: NetMessage) {
        switch message {
        case .caps(let caps):
            remoteCaps = caps
        case .hello(let remote):
            remoteTeam = remote
            guard isHost else { return }
            // An old build sends no caps (or another version): the two cannot play together.
            guard let caps = remoteCaps, caps.v == NetProtocolVersion.current else {
                failIncompatible()
                return
            }
            guard var start = startProvider?(remote) else { return }
            start.fieldAspect = Self.sharedPitchAspect(Self.nativePitchAspect, caps.aspect)
            start.proto = NetProtocolVersion.current
            send(.start(start), reliable: true)
            matchStart = start
            // The match starts on the relay at once; the direct link is an upgrade that may come later.
            if RealtimeChannel.directAllowed {
                let key = UInt32.random(in: 1...UInt32.max)
                send(.rt(name: token, key: key), reliable: true)
                realtime.startHost(serviceName: token, key: key)
            }
        case .start(let start):
            guard !isHost else { return }
            // Both phones lay out the pitch the host names: it has to be a real one (an absurd value
            // would give an engine that cannot be simulated).
            guard start.proto == NetProtocolVersion.current, let aspect = start.fieldAspect, aspect.isFinite else {
                failIncompatible()
                return
            }
            var agreed = start
            agreed.fieldAspect = min(max(aspect, NetTuning.minPitchAspect), NetTuning.maxPitchAspect)
            matchStart = agreed
        case .rt(let name, let key):
            if !isHost { realtime.startGuest(serviceName: name, key: key) }
        default:
            if let handler { handler(message) } else { queued.append(message) }
        }
    }

    /// The other phone runs a build this one cannot play with: say so and let go of it.
    private func failIncompatible() {
        connectedPeer = nil
        remoteCaps = nil
        expectedDecline = nil
        connectingSerial += 1
        realtime.stop()
        session.disconnect()
        status = .failed(Self.updateMessage)
    }

    private func peerConnected(_ peer: MCPeerID) {
        // Only a connection this phone is waiting for: an invitation that was withdrawn and then
        // accepted on the other phone must not pull this one into a match.
        switch status {
        case .inviting(let invited) where invited == peer: break
        case .connecting: break
        default:
            // (Never while a match partner is connected: that would hang up on them.)
            if connectedPeer == nil { session.disconnect() }
            return
        }
        expectedDecline = nil
        connectingSerial += 1
        connectedPeer = peer
        stopDiscovery()
        status = .connected
        Haptics.shared.goal()
        // Real-time packets ride the session unreliably until (and whenever) the direct link is not up.
        let session = session
        realtime.setRelay { data in
            try? session.send(data, toPeers: [peer], with: .unreliable)
        }
        send(.caps(NetCaps(v: NetProtocolVersion.current, aspect: Self.nativePitchAspect)), reliable: true)
        send(.hello(team), reliable: true)
    }

    private func peerDisconnected(_ peer: MCPeerID) {
        if connectedPeer == peer {
            connectedPeer = nil
            remoteCaps = nil
            realtime.stop()
            if matchStart != nil {
                if let onDisconnect { onDisconnect() } else { missedDisconnect = true }
            } else {
                status = .failed("Lost the connection. Try again.")
            }
            return
        }
        if expectedDecline == peer {
            // Both tapped each other: this is the other phone turning down our invitation while the
            // one we accepted is still coming up. `beginConnecting` limits the wait.
            expectedDecline = nil
            return
        }
        if case .inviting(let invited) = status, invited == peer {
            let name = peers.first { $0.peerID == peer }?.team.name ?? "They"
            notice = "\(name) didn't join this time."
            status = .searching
        } else if case .connecting = status {
            status = .failed("Couldn't connect. Try again.")
        }
    }
}

// MARK: - Multipeer delegates (called on background queues)

extension NearbyService: MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch state {
                case .connected: self.peerConnected(peerID)
                case .notConnected: self.peerDisconnected(peerID)
                case .connecting:
                    if case .inviting(let invited) = self.status, invited == peerID {
                        // Longer than the invitation itself, whenever the session starts to report it.
                        self.beginConnecting(peerID.displayName, timeout: Self.invitationTimeout + 5)
                    }
                @unknown default: break
                }
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        // Real-time packets are binary (type bytes 0x01...0x04) and never touch JSON or the main
        // thread; control messages are JSON objects and start with "{".
        if data.first != 0x7B {
            realtime.ingest(data, via: .relay)
            return
        }
        guard let message = try? JSONDecoder().decode(NetMessage.self, from: data) else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // Only the match partner talks to this phone.
                if let partner = self.connectedPeer, partner != peerID { return }
                self.receive(message)
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        guard let context, let invite = try? JSONDecoder().decode(NetInvite.self, from: context) else {
            invitationHandler(false, nil)
            return
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let peer = NearbyPeer(peerID: peerID, team: invite.team, premium: invite.premium, token: invite.token)
                switch self.status {
                case .inviting(let invited) where invited == peerID:
                    // Both tapped each other at once: the lower token accepts.
                    if self.token < invite.token {
                        self.incoming = peer
                        self.invitationHandler = invitationHandler
                        self.respond(accept: true)
                        // Our own invitation to them is still open, and they will turn it down.
                        self.expectedDecline = peerID
                    } else {
                        invitationHandler(false, nil)
                    }
                case .searching where self.incoming == nil:
                    self.showIncoming(peer, handler: invitationHandler)
                    Haptics.shared.tick()
                default:
                    invitationHandler(false, nil)
                }
            }
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.needsPermission = true }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        let team = info?["t"].flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(TeamStyle.self, from: $0) }
        let premium = info?["p"] == "1"
        let token = info?["k"] ?? ""
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard peerID != self.myPeer, token != self.token else { return }
                let peer = NearbyPeer(peerID: peerID, team: team ?? TeamStyle.defaultAway.withValidName(fallback: peerID.displayName),
                                      premium: premium, token: token)
                if let i = self.peers.firstIndex(where: { $0.peerID == peerID || $0.token == token }) {
                    self.peers[i] = peer
                } else {
                    self.peers.append(peer)
                    Haptics.shared.tick()
                }
            }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.peers.removeAll { $0.peerID == peerID } }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.needsPermission = true }
        }
    }
}
extension NearbyService: Identifiable {}
