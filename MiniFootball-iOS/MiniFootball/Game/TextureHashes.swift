#if DEBUG
import CryptoKit
import UIKit

extension TextureFactory {
    /// Prints one `TEXHASH <name> <sha256>` line per generated image (launch argument `-qaTextureHashes`).
    /// The MEDIUM code path must print exactly the baseline values recorded in DESIGN.md section 5.
    static func debugPrintHashes() {
        func sha(_ image: UIImage) -> String {
            guard let data = image.pngData() else { return "nil" }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let size = CGSize(width: 390, height: 844)
        let field = CGRect(x: 5, y: 69, width: 380, height: 715)
        let geometry = PitchGeometry(sceneSize: size, field: field, goalWidth: 380 * 0.36)
        for theme in PitchTheme.allCases {
            print("TEXHASH pitch.\(theme.rawValue) \(sha(pitchImage(geometry, palette: theme.palette, theme: theme)))")
        }
        for pattern in KitPattern.allCases {
            let team = TeamStyle(name: "T", primary: RGBA(hex: 0x2563EB), secondary: RGBA(hex: 0xF8FAFC), pattern: pattern)
            print("TEXHASH paddle.\(pattern.rawValue) \(sha(paddleImage(team: team, diameter: 64)))")
        }
        let accent = UIColor(red: 0.13, green: 0.83, blue: 0.93, alpha: 1)
        for style in BallStyle.allCases {
            print("TEXHASH ball.\(style.rawValue) \(sha(ballImage(style: style, diameter: 34, accent: accent)))")
        }
        print("TEXHASH softDot \(sha(softDot()))")
        print("TEXHASH ring \(sha(ringImage()))")
        print("TEXHASH confetti \(sha(confettiPiece()))")
        print("TEXHASH shadow \(sha(shadowImage(diameter: 80)))")
    }
}
#endif
