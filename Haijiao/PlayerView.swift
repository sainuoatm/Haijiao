import SwiftUI
import AVKit
import UIKit

/// 自定义全屏播放器：单击显隐控制层、双击左右 ±10s、长按 2x、横拖 seek 预览、倍速菜单、进度拖动
struct FullscreenPlayerView: View {
    let player: AVPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var showControls = true
    @State private var isPlaying = false
    @State private var current: Double = 0
    @State private var duration: Double = 0
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var speed: Float = 1.0
    @State private var hud: String?
    @State private var longPressing = false
    @State private var seekPreview: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var timeObserver: Any?
    @State private var orientation: UIInterfaceOrientationMask = .landscapeRight
    @StateObject private var pip = PiPManager()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                PlayerLayerView(player: player, pip: pip)
                    .ignoresSafeArea()
                    .gesture(tapGestures(width: geo.size.width))
                    .gesture(dragGesture(width: geo.size.width))
                    .simultaneousGesture(longPressGesture)

                if let hud {
                    Text(hud)
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Capsule())
                }
                if let seekPreview {
                    VStack {
                        Spacer()
                        Text("\(fmt(seekPreview)) / \(fmt(duration))")
                            .font(.title3.monospacedDigit()).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Capsule())
                        Spacer().frame(height: 90)
                    }
                }

                if showControls {
                    VStack {
                        HStack {
                            Button { close() } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title2).foregroundStyle(.white.opacity(0.9))
                            }
                            Spacer()
                            Button { rotateOrientation() } label: {
                                Image(systemName: "rotate.right")
                                    .font(.title3).foregroundStyle(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Color.black.opacity(0.45)).clipShape(Capsule())
                            }
                            if pip.isSupported {
                                Button { pip.toggle() } label: {
                                    Image(systemName: "pip.enter")
                                        .font(.title3).foregroundStyle(.white)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Color.black.opacity(0.45)).clipShape(Capsule())
                                }
                            }
                            Menu {
                                ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { s in
                                    Button {
                                        speed = s
                                        if isPlaying { player.rate = s }
                                        showHUD("\(trimSpeed(s))x")
                                    } label: {
                                        if s == speed { Label("\(trimSpeed(s))x", systemImage: "checkmark") }
                                        else { Text("\(trimSpeed(s))x") }
                                    }
                                }
                            } label: {
                                Text("\(trimSpeed(speed))x")
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Color.black.opacity(0.45)).clipShape(Capsule())
                            }
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            Button { togglePlay() } label: {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title3).foregroundStyle(.white).frame(width: 36)
                            }
                            Text(fmt(scrubbing ? scrubValue : current))
                                .font(.caption.monospacedDigit()).foregroundStyle(.white)
                            Slider(value: Binding(
                                get: { scrubbing ? scrubValue : current },
                                set: { scrubValue = $0 }
                            ), in: 0...max(duration, 1)) { editing in
                                scrubbing = editing
                                if !editing {
                                    seek(to: scrubValue)
                                    scheduleHide()
                                }
                            }
                            .tint(.white)
                            Text(fmt(duration))
                                .font(.caption.monospacedDigit()).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.black.opacity(0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .padding()
                    .transition(.opacity)
                }
            }
        }
        .statusBarHidden()
        .onAppear { start() }
        .onDisappear { stop() }
    }

    // MARK: 手势

    private func tapGestures(width: CGFloat) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                if value.location.x < width / 2 {
                    seek(by: -10); showHUD("-10s")
                } else {
                    seek(by: 10); showHUD("+10s")
                }
            }
            .exclusively(before: TapGesture().onEnded {
                withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                if showControls { scheduleHide() }
            })
    }

    private var longPressGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .onEnded { _ in
                longPressing = true
                if isPlaying { player.rate = 2.0 }
                showHUD("2x 快进中")
            }
            .sequenced(before: DragGesture(minimumDistance: 0).onEnded { _ in
                if longPressing {
                    longPressing = false
                    if isPlaying { player.rate = speed }
                    hud = nil
                }
            })
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard duration > 0, abs(value.translation.width) > abs(value.translation.height) else { return }
                let delta = Double(value.translation.width / width) * min(duration, 120)
                seekPreview = min(max(current + delta, 0), duration)
            }
            .onEnded { _ in
                if let target = seekPreview { seek(to: target) }
                seekPreview = nil
            }
    }

    // MARK: 播放控制

    private func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        orientation = .landscapeRight
        requestOrientation(orientation)
        player.play()
        player.rate = speed
        isPlaying = true
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { t in
            if !scrubbing { current = t.seconds.isFinite ? t.seconds : 0 }
            if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
            isPlaying = player.rate > 0
        }
        scheduleHide()
    }

    private func stop() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        hideTask?.cancel()
        if !pip.isActive { player.pause() }
        requestOrientation(.portrait)
    }

    private func close() {
        player.pause()
        dismiss()
    }

    private func togglePlay() {
        if isPlaying { player.pause() } else { player.play(); player.rate = speed }
        isPlaying.toggle()
        scheduleHide()
    }

    private func seek(by delta: Double) {
        seek(to: min(max(current + delta, 0), max(duration, 0)))
    }

    private func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        current = seconds
    }

    private func showHUD(_ text: String) {
        hud = text
        Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            if hud == text && !longPressing { hud = nil }
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && isPlaying {
                withAnimation(.easeInOut(duration: 0.25)) { showControls = false }
            }
        }
    }

    /// 每次点击旋转 90 度：右横屏 → 竖屏 → 左横屏 → 倒竖屏 → …
    private func rotateOrientation() {
        switch orientation {
        case .landscapeRight: orientation = .portrait
        case .portrait: orientation = .landscapeLeft
        case .landscapeLeft: orientation = .portraitUpsideDown
        default: orientation = .landscapeRight
        }
        requestOrientation(orientation)
        scheduleHide()
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let t = Int(s)
        return t >= 3600
            ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
            : String(format: "%02d:%02d", t / 60, t % 60)
    }

    private func trimSpeed(_ s: Float) -> String {
        s == floor(s) ? String(Int(s)) : String(s)
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let pip: PiPManager
    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView(player: player)
        pip.attach(layer: v.playerLayer)
        return v
    }
    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

final class PlayerUIView: UIView {
    let playerLayer = AVPlayerLayer()
    init(player: AVPlayer) {
        super.init(frame: .zero)
        backgroundColor = .black
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}


/// 画中画：按钮触发 + 切后台自动小窗（canStartPictureInPictureAutomaticallyFromInline）
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published var isActive = false
    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    private var controller: AVPictureInPictureController?

    func attach(layer: AVPlayerLayer) {
        guard isSupported, controller == nil else { return }
        controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        isActive = true
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        isActive = false
    }
}
