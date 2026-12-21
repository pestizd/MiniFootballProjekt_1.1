import SwiftUI
import UIKit

/// SwiftUI host for a match drawn through the Metal post chain (HIGH tier).
/// Drop-in for `SpriteView(scene:isPaused:...)`: same scene instance, same touches, same pause rule.
/// `onFailure` is called on the main actor, at most once, AFTER the scene has been detached and is ready
/// to be presented by a `SpriteView` again. The caller then switches to `SpriteView` and sets
/// `scene.profile = Graphics.profile(postFXActive: false)`.
struct MetalMatchSurface: UIViewRepresentable {
    let scene: GameScene
    let isPaused: Bool
    let onFailure: @MainActor () -> Void

    func makeUIView(context: Context) -> UIView {
        if let view = MetalMatchView.make(scene: scene, onFailure: onFailure) {
            view.isRenderingPaused = isPaused
            return view
        }
        // The chain is not available after all: an empty view for this one pass, then the
        // caller swaps in a SpriteView. The scene was never attached, so there is nothing to undo.
        let view = UIView()
        view.backgroundColor = scene.backgroundColor
        let fail = onFailure
        DispatchQueue.main.async { fail() }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? MetalMatchView)?.isRenderingPaused = isPaused
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        (uiView as? MetalMatchView)?.shutDown()
    }
}
