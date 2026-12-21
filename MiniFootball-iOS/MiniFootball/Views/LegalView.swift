import SwiftUI

enum LegalDocument: String, Identifiable {
    case terms, privacy
    var id: String { rawValue }

    var title: String { self == .terms ? "Terms of Service" : "Privacy Policy" }
    static let effectiveDate = "December 21, 2026"

    var sections: [(heading: String, body: String)] {
        switch self {
        case .terms:
            return [
                ("Agreement", "By downloading or using Air Football (the \"App\") you agree to these Terms of Service. If you do not agree, please do not use the App. Your use of the App is also subject to Apple's Licensed Application End User License Agreement (the \"Standard EULA\"); where these Terms and the Standard EULA conflict, the Standard EULA applies."),
                ("Licence", "We grant you a personal, non-exclusive, non-transferable, revocable licence to use the App on Apple devices that you own or control, for your own non-commercial entertainment, as permitted by the App Store Usage Rules. You may not copy, modify, reverse engineer, resell or redistribute the App or any part of it, except where the law allows this."),
                ("Premium", "Air Football is free to play. Air Football Premium is an optional one-time, non-consumable in-app purchase that unlocks extra pitches, balls, kits, patterns and custom colours. It is not a subscription and does not renew. Payment is charged to your Apple ID by Apple when you confirm the purchase. Premium is tied to your Apple ID and can be restored on your other devices with \"Restore Purchase\". Refunds are handled by Apple under its policies; you can request one at reportaproblem.apple.com. Features included in Premium may be improved or changed over time."),
                ("Offline play and iCloud", "The App works fully offline, except Nearby play, which connects two nearby devices directly and needs the Local Network permission. If you are signed in to iCloud, your settings, customisation and stats are synced between your devices through your private iCloud account. Syncing depends on Apple's iCloud service, which we do not control, and we cannot guarantee it is always available or that data is never lost."),
                ("Playing safely", "The App can be played by two people holding one device. Please play in a safe place, hold the device securely and take breaks. You are responsible for any damage to your device while using the App."),
                ("Intellectual property", "The App, including its code, design, graphics and text, is owned by us or our licensors and is protected by copyright and other laws. Sound effects are from Dustyroom Casual Game Sounds (CC0). All rights not expressly granted are reserved."),
                ("Disclaimer", "The App is provided \"as is\" and \"as available\" without warranties of any kind, to the fullest extent permitted by law. We do not warrant that the App will be uninterrupted or error-free. Nothing in these Terms limits any rights you have under consumer protection laws that cannot be waived."),
                ("Limitation of liability", "To the fullest extent permitted by law, we are not liable for any indirect, incidental, special or consequential damages, or any loss of data, arising from your use of the App. Our total liability for any claim relating to the App is limited to the amount you paid for it, if anything."),
                ("Changes", "We may update these Terms from time to time. The current version is always available in the App under Settings. If you keep using the App after a change, you accept the updated Terms."),
                ("Contact", "Questions about these Terms can be sent through the support link on the App's App Store page."),
            ]
        case .privacy:
            return [
                ("Summary", "Air Football does not collect, store or share any personal data. We have no accounts, no analytics, no advertising and no tracking. The App does not connect to any server of ours."),
                ("Data stored on your device", "Your settings (such as team names, colours, pitch, ball, sound and haptics), your match stats and your Premium status are stored on your device. Nearby play shares a small part of this with nearby devices, as described under \"Nearby play\" below."),
                ("iCloud sync", "If you are signed in to iCloud, the same settings and stats are also saved to your private iCloud key-value storage so they can follow you to your other devices. This data is stored by Apple in your own iCloud account under Apple's privacy policy. We cannot see or access it. You can turn this off at any time in the Settings app under your name › iCloud."),
                ("Purchases", "If you buy Premium, the payment is processed entirely by Apple. We never receive your name, email address, payment details or any other personal information. The App only learns from Apple whether Premium has been purchased on your Apple ID."),
                ("Nearby play", "Nearby play lets two devices play each other without the internet. While the Nearby screen is open, your team name, your kit and whether Premium is unlocked are visible to nearby devices running Air Football. During a match, match data (such as player and ball positions and the score) is sent directly to the other device over the local network or peer-to-peer Wi-Fi. This data is not encrypted by the App, and it never goes to a server or to us. Nearby play needs the Local Network permission; if you do not open the Nearby screen, nothing is shared."),
                ("Team names", "Team names you type are stored on your device and in your private iCloud, as described above, and are shown to nearby devices during Nearby play. They are never sent to us."),
                ("Children", "The App is suitable for all ages and collects no data from anyone, including children."),
                ("Deleting your data", "Deleting the App removes its data from your device. Use \"Reset stats\" and \"Reset kits, pitch & ball\" in the App to clear your data, which also clears the synced copy in iCloud."),
                ("Changes", "If this policy changes, the updated version will be available in the App under Settings, with a new effective date."),
                ("Contact", "Questions about privacy can be sent through the support link on the App's App Store page."),
            ]
        }
    }
}

struct LegalView: View {
    let document: LegalDocument
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Effective \(LegalDocument.effectiveDate)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    ForEach(document.sections, id: \.heading) { section in
                        GlassCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(section.heading).font(.headline)
                                Text(section.body)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
