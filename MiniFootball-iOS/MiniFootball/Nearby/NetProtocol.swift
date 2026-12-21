import Foundation

// Messages between the two phones in a Nearby match.
//
// The host runs the match. Positions are sent normalised (0...1) in the
// host's coordinates, so phones with different screen sizes agree; the
// joining phone mirrors them so its own player is at the bottom.

/// Everything the joining phone needs to set up the same match as the host.
struct NetStart: Codable, Equatable {
    var setup: MatchSetup
    var hostTeam: TeamStyle
    var guestTeam: TeamStyle
    var theme: PitchTheme
    var ball: BallStyle
    /// Pitch height / width both phones lay out (protocol 2). nil from an old build.
    var fieldAspect: Double? = nil
    /// `NetProtocolVersion.current` of the host. nil from an old build.
    var proto: Int? = nil
}

/// What a phone tells the other right after connecting (sent before `.hello`).
struct NetCaps: Codable, Equatable {
    /// `NetProtocolVersion.current`.
    var v: Int
    /// This phone's native pitch aspect (height / width).
    var aspect: Double
}

enum NetMessage: Codable {
    case hello(TeamStyle)
    case caps(NetCaps)
    case start(NetStart)
    case ready
    case rt(name: String, key: UInt32)
    case pause(Bool)
    case rematchRequest
    case rematch
    case bye
}

/// What an invitation carries: who is asking, and whether they can host.
struct NetInvite: Codable {
    var team: TeamStyle
    var premium: Bool
    var token: String
}
