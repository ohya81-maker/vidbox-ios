import SwiftUI
import Combine
import ARKit
import AVFoundation

/// 키즈 보호 기능 (키즈에서 영상을 볼 때만 작동).
/// 1) 가까이 보기 방지: 전면 TrueDepth 카메라(ARKit)로 얼굴 거리를 재서, 설정한 거리보다
///    가까우면 화면을 어둡게 하고 "떨어져 보세요" 안내 + 재생 일시정지. 멀어지면 다시 재생.
/// 2) 시청 시간 제한: 이어 보는 동안 시간을 세다가 한도에 도달하면 앱을 잠근다(검은 전체화면).
///    날짜 누적이 아니라 "한 번 보기(세션)" 기준 — 잠긴 뒤 보호자가 풀고 다시 보면 한도를 처음부터 새로 쓴다.
///
/// 카메라 프레임은 전부 기기 안에서만 처리하고 저장·전송하지 않는다.
@MainActor
final class KidsGuard: NSObject, ObservableObject {
    static let shared = KidsGuard()

    // 설정 키 (UserDefaults / @AppStorage 공용)
    static let proximityOnKey = "kidsProximityOn"
    static let thresholdKey = "kidsProximityCm"
    static let timeLimitOnKey = "kidsTimeLimitOn"
    static let timeLimitMinKey = "kidsTimeLimitMin"

    // 오버레이가 지켜보는 상태
    @Published private(set) var tooClose = false      // 얼굴이 너무 가까움
    @Published private(set) var timeWarning = false   // 종료 1분 전 안내
    @Published private(set) var locked = false        // 시청 시간 끝 → 잠금

    /// 이 기기가 얼굴 거리 측정을 지원하는지 (Face ID TrueDepth 카메라 필요)
    var proximitySupported: Bool { ARFaceTrackingConfiguration.isSupported }
    @Published private(set) var cameraDenied = false

    private let p = PlayerManager.shared
    private var cancellables: Set<AnyCancellable> = []

    // 근접 측정
    private let arSession = ARSession()
    private var arRunning = false
    private var proximityPaused = false   // 근접 때문에 우리가 일시정지했는지
    private var readings: [Double] = []    // 최근 거리값(흔들림 완화)
    nonisolated(unsafe) private var lastEmit = Date.distantPast

    private var currentVideoID: String?   // 영상이 바뀌면 추적을 리셋

    // 시간 제한
    private var ticker: Timer?
    private var sessionSeconds: Double = 0
    private var wasActive = false

    // MARK: 설정값

    private var proximityOn: Bool { UserDefaults.standard.bool(forKey: Self.proximityOnKey) }
    private var timeLimitOn: Bool { UserDefaults.standard.bool(forKey: Self.timeLimitOnKey) }
    private var thresholdCm: Double {
        let v = UserDefaults.standard.double(forKey: Self.thresholdKey)
        return v > 0 ? v : 30
    }
    private var limitSeconds: Double {
        let m = UserDefaults.standard.integer(forKey: Self.timeLimitMinKey)
        return Double(m > 0 ? m : 30) * 60
    }

    /// 키즈 영상이 켜져 있는 상태(재생/일시정지 무관)
    private var active: Bool { p.isKids && p.current != nil && !p.audioOnly }

    private override init() {
        super.init()
        // 재생 상태가 바뀔 때마다 다시 판단 (한 박자 뒤에 읽어 값이 확정된 뒤 평가)
        for publisher in [
            p.$isKids.map { _ in () }.eraseToAnyPublisher(),
            p.$current.map { _ in () }.eraseToAnyPublisher(),
            p.$audioOnly.map { _ in () }.eraseToAnyPublisher(),
            p.$isExpanded.map { _ in () }.eraseToAnyPublisher(),
            p.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
        ] {
            publisher.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.evaluate() }
                .store(in: &cancellables)
        }
    }

    // MARK: 켜고 끄기 판단

    /// 설정을 바꿨을 때 UI가 부른다 (가까이 보기 방지를 켜면 카메라 권한 요청)
    func settingsChanged() {
        if proximityOn && proximitySupported {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    self.cameraDenied = !granted
                    self.evaluate()
                }
            }
        } else {
            evaluate()
        }
    }

    private func evaluate() {
        let now = active
        // 키즈 영상을 새로 시작하면(세션 시작) 시청 시간을 처음부터 다시 센다
        if now && !wasActive && !locked {
            sessionSeconds = 0
            timeWarning = false
        }
        // 키즈 재생이 완전히 끝나면 상태 초기화
        if !p.isKids {
            sessionSeconds = 0
            if locked { locked = false }
            timeWarning = false
        }
        wasActive = now

        // 가까이 보기 방지
        if now && proximityOn && proximitySupported && !locked {
            if !arRunning {
                startProximity()
            } else if p.current?.id != currentVideoID {
                // 다음 영상으로 넘어가면 추적·상태를 새로 (세션이 꼬여 감지가 멈추는 것 방지)
                refreshProximity()
            }
            currentVideoID = p.current?.id
        } else {
            stopProximity()
            if tooClose { tooClose = false }
            currentVideoID = nil
        }

        // 시청 시간 제한
        if now && timeLimitOn {
            startTicker()
        } else {
            stopTicker()
        }
    }

    // MARK: 시청 시간

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard timeLimitOn, active, !locked, p.isPlaying else { return }
        sessionSeconds += 1
        let remaining = limitSeconds - sessionSeconds
        timeWarning = remaining <= 60 && remaining > 0
        if remaining <= 0 { lock() }
    }

    private func lock() {
        locked = true
        timeWarning = false
        proximityPaused = false
        stopProximity()
        tooClose = false
        p.player.pause() // 일시정지하면 isPlaying=false가 되어 화면 깨우기도 자동 해제(자동 잠금 허용)
    }

    /// 보호자가 잠금을 푼다 → 시간을 처음부터 새로, 이어서 볼 수 있게
    func unlock() {
        sessionSeconds = 0
        locked = false
        timeWarning = false
        if !p.userPaused {
            p.activateAudioSession()
            p.player.play()
        }
        evaluate()
    }

    // MARK: 얼굴 거리 (ARKit)

    private func startProximity() {
        guard !arRunning, proximitySupported else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) != .denied else {
            cameraDenied = true
            return
        }
        arSession.delegate = self
        runAR()
        arRunning = true
    }

    /// 얼굴추적 설정을 (다시) 실행한다. 영상 전환·카메라 중단 복구 때 호출.
    private func runAR() {
        let config = ARFaceTrackingConfiguration()
        config.isLightEstimationEnabled = false
        arSession.run(config, options: [.resetTracking, .removeExistingAnchors])
        // ARKit이 오디오 세션을 건드릴 수 있으니 재생용 세션을 다시 살린다
        p.activateAudioSession()
    }

    /// 다음 영상으로 넘어갈 때: 추적을 새로 하고 가까움/일시정지 상태를 초기화
    private func refreshProximity() {
        readings.removeAll()
        tooClose = false
        proximityPaused = false
        if arRunning { runAR() }
    }

    private func stopProximity() {
        guard arRunning else { return }
        arSession.pause()
        arRunning = false
        readings.removeAll()
    }

    /// 거리값(cm)을 받아 임계값과 비교 (경계에서 깜빡이지 않게 여유 5cm + 최근값 중앙값)
    private func updateDistance(_ cm: Double) {
        guard !locked, active else { return }
        readings.append(cm)
        if readings.count > 3 { readings.removeFirst() }
        let sorted = readings.sorted()
        let median = sorted[sorted.count / 2]

        let threshold = thresholdCm
        let shouldClose = tooClose ? median < threshold + 5 : median < threshold
        guard shouldClose != tooClose else { return }
        tooClose = shouldClose
        if shouldClose {
            if p.isPlaying {
                p.player.pause()
                proximityPaused = true
            }
        } else if proximityPaused {
            proximityPaused = false
            if !p.userPaused {
                p.activateAudioSession()
                p.player.play()
            }
        }
    }
}

// MARK: - ARSession 콜백 (백그라운드 큐 → 메인으로 전달)

extension KidsGuard: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // 초당 약 6번으로 제한 (프레임은 60fps로 들어온다)
        let now = Date()
        if now.timeIntervalSince(lastEmit) < 0.15 { return }
        lastEmit = now

        var cm: Double?
        for anchor in frame.anchors {
            guard let face = anchor as? ARFaceAnchor, face.isTracked else { continue }
            let cam = frame.camera.transform.columns.3
            let f = face.transform.columns.3
            let dx = cam.x - f.x, dy = cam.y - f.y, dz = cam.z - f.z
            cm = Double((dx * dx + dy * dy + dz * dz).squareRoot()) * 100
            break
        }
        guard let cm else { return }
        Task { @MainActor in self.updateDistance(cm) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor in self.arRunning = false }
    }

    // 영상 재생·앱 전환 등으로 카메라가 잠깐 끊겼다가 돌아오면 추적을 다시 건다
    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        Task { @MainActor in if self.arRunning { self.runAR() } }
    }
}

// MARK: - 오버레이 뷰

/// 얼굴이 너무 가까울 때: 영상 위를 어둡게 + 안내 (재생 화면 Stage 안에 얹는다)
struct KidsProximityOverlay: View {
    @ObservedObject private var kids = KidsGuard.shared

    var body: some View {
        if kids.tooClose && !kids.locked {
            ZStack {
                Color.black.opacity(0.9).ignoresSafeArea()
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 54))
                        .symbolRenderingMode(.hierarchical)
                    Text("너무 가까워요!")
                        .font(.system(size: 26, weight: .heavy, design: .rounded))
                    Text("화면에서 조금 떨어져 볼까요?")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
            }
            .contentShape(Rectangle()) // 가까운 동안 영상 터치 막기
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: kids.tooClose)
        }
    }
}

/// 종료 1분 전 안내 배너 (상단)
struct KidsTimeBanner: View {
    @ObservedObject private var kids = KidsGuard.shared

    var body: some View {
        if kids.timeWarning && !kids.tooClose && !kids.locked {
            VStack {
                HStack(spacing: 8) {
                    Image(systemName: "hourglass")
                    Text("곧 쉬는 시간이에요 — 1분 뒤에 끝나요")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.orange.opacity(0.95), in: Capsule())
                .padding(.top, 14)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.easeInOut(duration: 0.25), value: kids.timeWarning)
        }
    }
}

/// 시청 시간이 끝나면 앱 전체를 덮는 잠금 화면 (보호자만 길게 눌러 해제)
struct KidsLockView: View {
    @ObservedObject private var kids = KidsGuard.shared
    @State private var holdProgress = 0.0

    var body: some View {
        if kids.locked {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 18) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("오늘 시청 끝!")
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    Text("이제 쉬는 시간이에요 😊")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))

                    unlockButton
                        .padding(.top, 24)
                }
                .padding(32)
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: kids.locked)
        }
    }

    /// 보호자 해제: 3초간 길게 누르기
    private var unlockButton: some View {
        ZStack {
            Capsule().fill(.white.opacity(0.12))
            Capsule().fill(.white.opacity(0.22))
                .scaleEffect(x: holdProgress, anchor: .leading)
            Label("보호자 — 길게 눌러 해제", systemImage: "lock.open.fill")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
        }
        .frame(height: 50)
        .frame(maxWidth: 280)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: 3, maximumDistance: 40) {
            KidsGuard.shared.unlock()
        } onPressingChanged: { pressing in
            withAnimation(pressing ? .linear(duration: 3) : .easeOut(duration: 0.2)) {
                holdProgress = pressing ? 1 : 0
            }
        }
    }
}
