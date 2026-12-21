import SwiftUI

/// Intro: the ball rolls onto the pitch, a player glides in and strikes it
/// towards the camera, and the home screen opens out from the ball.
/// Tap anywhere to skip.
struct SplashView: View {
    /// Called when the reveal starts, so the home screen can animate in under it.
    var onReveal: () -> Void = {}
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var ballX: CGFloat = -360
    @State private var ballSpin: Double = -540
    @State private var ballScale: CGFloat = 1
    @State private var ballOpacity: Double = 1
    @State private var streaks = false
    @State private var paddleY: CGFloat = 420
    @State private var paddleOpacity: Double = 0
    @State private var shockwave = false
    @State private var struck = false
    @State private var titleIn = false
    @State private var textGone = false
    @State private var ballCenter: CGPoint = .zero
    @State private var hole: CGFloat = 0
    @State private var revealing = false
    @State private var finished = false

    private let ballSize: CGFloat = 120

    var body: some View {
        GeometryReader { geo in
            content
                .mask {
                    // An iris that opens from the ball and reveals the home screen.
                    Rectangle()
                        .overlay {
                            Circle()
                                .frame(width: hole, height: hole)
                                .position(ballCenter)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .onAppear {
                    if ballCenter == .zero { ballCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.4) }
                }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { Task { await reveal(fast: true) } }
        .task { await play() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Air Football")
    }

    private var content: some View {
        // LOW graphics tier: no live blurs (the scale and fade carry the motion).
        let blurs = Graphics.menu.menuBlur
        return ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.78, blue: 0.5), Color(red: 0.03, green: 0.36, blue: 0.4),
                                    Color(red: 0.04, green: 0.08, blue: 0.2)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            PitchLines()
                .stroke(.white.opacity(0.08), lineWidth: 3)
                .padding(28)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()
                ZStack {
                    // Soft shadow under the ball.
                    Ellipse()
                        .fill(.black.opacity(0.25))
                        .frame(width: ballSize * 0.9, height: 20)
                        .blur(radius: 6)
                        .offset(x: ballX, y: ballSize * 0.55)
                        .opacity(ballOpacity * (struck ? 0 : 1))

                    // Speed streaks while the ball rolls in.
                    VStack(spacing: 18) {
                        ForEach(0..<3, id: \.self) { i in
                            Capsule()
                                .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.55)],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: i == 1 ? 130 : 90, height: 6)
                        }
                    }
                    .offset(x: ballX - ballSize * 0.95)
                    .opacity(streaks ? 1 : 0)

                    // Strike shockwave.
                    Circle()
                        .stroke(.white, lineWidth: shockwave ? 1.5 : 12)
                        .frame(width: ballSize, height: ballSize)
                        .scaleEffect(shockwave ? 3.4 : 0.9)
                        .opacity(shockwave ? 0 : (struck ? 0.85 : 0))

                    BallView(style: .classic, size: ballSize)
                        .rotationEffect(.degrees(ballSpin))
                        .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
                        .scaleEffect(ballScale)
                        .blur(radius: struck && blurs ? 3 : 0)
                        .opacity(ballOpacity)
                        .offset(x: ballX)

                    // The striker glides up from below.
                    PaddleView(team: TeamStyle.presets[5], size: 92)
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
                        .offset(y: paddleY)
                        .opacity(paddleOpacity)
                }
                .frame(height: 260)
                .background {
                    // Measure where the ball sits, so the reveal opens exactly from it.
                    GeometryReader { g in
                        Color.clear.onAppear {
                            let f = g.frame(in: .named("splash"))
                            ballCenter = CGPoint(x: f.midX, y: f.midY)
                        }
                    }
                }

                VStack(spacing: 2) {
                    Text("AIR")
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .tracking(10)
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Football")
                        .font(.system(size: 56, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                }
                .scaleEffect(textGone ? 1.15 : (titleIn ? 1 : 0.92))
                .offset(y: titleIn ? 0 : 16)
                .opacity(titleIn && !textGone ? 1 : 0)
                .blur(radius: blurs ? (textGone ? 8 : (titleIn ? 0 : 6)) : 0)
                .padding(.top, 24)
                Spacer()
                Spacer()
            }
            .padding(.vertical, 50)
        }
        .coordinateSpace(name: "splash")
    }

    private func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func play() async {
        if reduceMotion {
            ballX = 0
            ballSpin = 0
            titleIn = true
            await wait(1.0)
            await reveal(fast: true)
            return
        }
        // The ball rolls in and settles on the centre spot.
        streaks = true
        withAnimation(.smooth(duration: 0.9)) {
            ballX = 0
            ballSpin = 0
        }
        withAnimation(.easeOut(duration: 0.7).delay(0.25)) { streaks = false }
        withAnimation(.smooth(duration: 0.8).delay(0.2)) { titleIn = true }
        await wait(0.65)

        // The player glides up behind it…
        withAnimation(.smooth(duration: 0.55)) {
            paddleY = 150
            paddleOpacity = 1
        }
        await wait(0.6)

        // …and strikes.
        withAnimation(.easeIn(duration: 0.1)) { paddleY = 92 }
        await wait(0.1)
        SoundManager.shared.play(.kick)
        Haptics.shared.hit(strength: 1)
        struck = true
        withAnimation(.easeOut(duration: 0.6)) { shockwave = true }
        withAnimation(.smooth(duration: 0.45)) { paddleY = 170 }
        withAnimation(.easeIn(duration: 0.55)) {
            ballSpin = 420
            ballScale = 7
            ballOpacity = 0
        }
        await wait(0.18)
        await reveal(fast: false)
    }

    /// Opens the iris from the ball, then removes the splash.
    private func reveal(fast: Bool) async {
        guard !revealing else { return }
        revealing = true
        onReveal()
        let duration = fast ? 0.45 : 0.7
        withAnimation(.easeOut(duration: 0.3)) { textGone = true }
        withAnimation(.timingCurve(0.65, 0, 0.35, 1, duration: duration)) { hole = 3000 }
        await wait(duration)
        guard !finished else { return }
        finished = true
        onFinished()
    }
}
