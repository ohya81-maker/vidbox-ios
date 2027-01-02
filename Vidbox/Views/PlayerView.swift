import SwiftUI
import UIKit

// MARK: - 전체 화면 플레이어

struct PlayerView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var dragOffset: CGFloat = 0
    @State private var showDescription = false
    @State private var showSave = false
    @State private var showDownload = false
    /// 다운로드한 파일 삭제 전 확인
    @State private var pendingDeleteFile: DownloadedFile?
    /// 받은 파일이 있는 곳 (보관함 › 저장 › 다운로드)
    @State private var showSavedDownloads = false
    @State private var relatedFilter = 0
    @State private var showComments = false
    @State private var navPath = NavigationPath()
    @State private var showJFSettings = false
    /// 댓글 창을 위로 쓸어 올려 화면 전체로 키운 상태
    @State private var commentsFull = false
    @State private var commentsDrag: CGFloat = 0
    /// 아래 목록을 위로 올린 만큼 (세로 영상은 이만큼 재생 화면이 줄어든다)
    @State private var scrollY: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject private var blocklist = Blocklist.shared
    /// 세로 화면에서 아래 목록을 끝까지 당겨 내리면: 영상만 화면 가운데 (YouTube처럼). 위로 쓸면 원래대로
    @State private var focusMode = false
    /// 영상만 보기에서 손가락을 따라 움직인 거리
    @State private var focusDrag: CGFloat = 0

    var body: some View {
        // 화면이 가로가 되면(폰을 돌리거나 전체화면 버튼) 영상만 꽉 차게
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height && UIDevice.current.userInterfaceIdiom == .phone
            Group {
                if (player.isFullscreen || landscape) && !player.audioOnly {
                    PlayerStage(fullscreen: true)
                        .ignoresSafeArea()
                        .statusBarHidden()
                        .persistentSystemOverlays(.hidden)
                        // 전체화면에서 아래로 쓸어내리거나 두 손가락으로 오므리면 일반 재생 화면으로
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 30, coordinateSpace: .global)
                                .onEnded { v in
                                    if v.translation.height > 90, abs(v.translation.height) > abs(v.translation.width) * 1.5 {
                                        exitFullscreen()
                                    }
                                }
                        )
                        .simultaneousGesture(
                            MagnifyGesture()
                                .onEnded { v in if v.magnification < 0.85 { exitFullscreen() } }
                        )
                } else if player.isQueueMode && (player.audioOnly || player.musicVideoMode) {
                    MusicPlayerView()
                } else {
                    // 채널 사진·이름을 누르면 YouTube처럼 채널 화면이 옆에서 밀려 들어온다 (뒤로 오면 그대로 재생 화면)
                    NavigationStack(path: $navPath) {
                        Group {
                            // 아이패드 가로(넓은 화면): YouTube처럼 왼쪽 약 2/3에 영상·정보·댓글, 오른쪽에 다음 영상
                            if UIDevice.current.userInterfaceIdiom == .pad && geo.size.width >= 900 {
                                wide(size: geo.size)
                            } else {
                                portrait(size: geo.size)
                            }
                        }
                            .toolbar(.hidden, for: .navigationBar)
                            .channelDestination()
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onChange(of: landscape) { _, isLandscape in
                player.deviceRotated(landscape: isLandscape)
            }
        }
        .background(player.isFullscreen ? Color.black : Color(.systemBackground))
        // 아래로 끌면 영상만이 아니라 재생 화면 전체가 같이 내려간다 (YouTube처럼)
        .offset(y: dragOffset)
        .sheet(isPresented: $showSave) {
            if let item = player.current { SaveToFolderSheet(item: item) }
        }
        // 시청 시간이 끝나면 재생 화면 전체를 덮는 잠금 (fullScreenCover 위를 덮으려면 여기에도 둔다)
        .overlay { KidsLockView() }
    }

    /// 세로 영상(쇼츠형)은 처음엔 화면을 크게 채우고, 아래 목록을 위로 쓸어 올리면
    /// YouTube처럼 재생 화면이 16:9 크기까지 줄어들며 목록이 따라 올라온다.
    private func portrait(size: CGSize) -> some View {
        let width = size.width
        let aspect = player.audioOnly ? 16 / 9 : min(16 / 9, max(player.videoAspect, 0.65))
        let tallHeight = width / aspect
        let compactHeight = min(tallHeight, width * 9 / 16)
        let stageHeight = showComments ? compactHeight : max(compactHeight, tallHeight - max(0, scrollY))
        // 아래 목록을 맨 위에서 더 당긴 만큼 (영상이 손가락을 따라 내려온다)
        let pull = showComments || focusMode ? 0 : max(0, -scrollY)
        // 영상만 보기: 화면 가운데
        let focusHeight = min(tallHeight, size.height * 0.92)
        let centerY = max(0, (size.height - focusHeight) / 2)
        let dark = focusMode || pull > 0
        return ZStack(alignment: .top) {
            // 당기는 만큼 바탕이 검게 (영상만 보기에서는 완전히 검게)
            Color.black
                .opacity(focusMode ? 1.0 : Double(min(1, pull / 120)))
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if let item = player.current {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            // 재생 화면(처음 크기)만큼 비워 두면, 목록 윗부분이 줄어드는 재생 화면 아래에 딱 붙어 따라 올라간다
                            Color.clear.frame(height: tallHeight - 4).id("top")
                            info(item)
                            commentsCard
                            upNext
                        }
                        .padding(.bottom, 12)
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { geo in
                        geo.contentOffset.y + geo.contentInsets.top
                    } action: { _, y in
                        scrollY = y
                    }
                    // 맨 위에서 충분히 당겼다 놓으면 영상이 자연스럽게 화면 가운데로
                    .onScrollPhaseChange { old, new in
                        if old == .interacting, new != .interacting, scrollY < -80, !focusMode, !showComments {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { focusMode = true }
                        }
                    }
                    .opacity(focusMode ? 0.0 : Double(max(0, 1 - pull / 160)))
                    .allowsHitTesting(!focusMode)
                    .onChange(of: item.id) { _, _ in
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
            } else {
                Spacer()
            }

            PlayerStage(fullscreen: false, height: focusMode ? focusHeight : stageHeight,
                        expanded: focusMode || stageHeight >= tallHeight - 1)
                .animation(.easeInOut(duration: 0.25), value: tallHeight)
                // 당기는 동안 손가락을 따라 내려오고, 영상만 보기에서는 가운데 (끌면 따라 움직임)
                .offset(y: focusMode ? centerY + focusDrag : pull)
                .zIndex(1)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 20, coordinateSpace: .global)
                        .onChanged { value in
                            if value.translation.height > 0 && abs(value.translation.height) > abs(value.translation.width) {
                                dragOffset = value.translation.height
                            }
                        }
                        .onEnded { value in
                            if value.translation.height > 120 { player.isExpanded = false }
                            withAnimation(.spring) { dragOffset = 0 }
                        },
                    including: focusMode ? .subviews : .all
                )

            // 댓글: YouTube처럼 영상은 위에서 계속 재생되고, 그 아래를 댓글 창이 채운다
            if showComments, let page = player.commentsPreview {
                VStack(spacing: 0) {
                    // 영상 자리는 비워 둔다 (터치는 그대로 영상으로). 위로 쓸어 올리면 0까지 줄어 화면 전체가 댓글
                    Color.clear
                        .frame(height: min(compactHeight, max(0, (commentsFull ? 0 : compactHeight) + commentsDrag)))
                        .allowsHitTesting(false)
                    CommentsPanel(first: page, onClose: {
                        withAnimation(.easeInOut(duration: 0.25)) { showComments = false; commentsFull = false }
                    }, onDrag: { dy in
                        commentsDrag = dy
                    }, onDragEnd: { dy in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                            if dy < -60 {
                                commentsFull = true
                            } else if dy > 60 {
                                // 아래로 쓸어내리면 (화면 전체 상태였어도) 바로 닫는다
                                showComments = false
                                commentsFull = false
                            }
                            commentsDrag = 0
                        }
                    })
                    .id(player.current?.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                }
                .transition(.move(edge: .bottom))
                .zIndex(1.5)
            }

            // 위로 올린 목록이 상단 시계(상태 표시줄) 영역으로 비쳐 보이지 않게 덮는다
            Color.clear
                .frame(height: 0)
                .background(dark ? Color.black : Color(.systemBackground), ignoresSafeAreaEdges: .top)
                .zIndex(2)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .contentShape(Rectangle())
        // 영상만 보기: 위아래로 끌면 영상이 따라오고, 충분히 끌고 놓으면 원래 자리로 부드럽게
        .simultaneousGesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .onChanged { v in
                    guard focusMode, abs(v.translation.height) > abs(v.translation.width) else { return }
                    focusDrag = v.translation.height
                }
                .onEnded { v in
                    guard focusMode else { return }
                    let dy = v.translation.height
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                        if abs(dy) > 70 { focusMode = false }
                        focusDrag = 0
                    }
                },
            including: focusMode ? .all : .subviews
        )
        .onDisappear { focusMode = false; focusDrag = 0 }
    }

    private func exitFullscreen() {
        withAnimation(.easeInOut(duration: 0.25)) { player.setFullscreen(false) }
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .onChanged { value in
                if value.translation.height > 0 && abs(value.translation.height) > abs(value.translation.width) {
                    dragOffset = value.translation.height
                }
            }
            .onEnded { value in
                if value.translation.height > 120 { player.isExpanded = false }
                withAnimation(.spring) { dragOffset = 0 }
            }
    }

    private func wide(size: CGSize) -> some View {
        let side: CGFloat = 24, gap: CGFloat = 20
        let leftWidth = ((size.width - side * 2 - gap) * 0.66).rounded()
        let aspect = player.audioOnly ? 16 / 9 : min(16 / 9, max(player.videoAspect, 0.65))
        let stageHeight = min(leftWidth / aspect, size.height * 0.64)
        return HStack(alignment: .top, spacing: gap) {
            VStack(alignment: .leading, spacing: 0) {
                PlayerStage(fullscreen: false, height: stageHeight, expanded: true)
                    .frame(width: leftWidth, height: stageHeight)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .simultaneousGesture(dismissDrag)
                if let item = player.current {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            info(item)
                            commentsCard
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .frame(width: leftWidth)

            ZStack(alignment: .top) {
                ScrollView {
                    upNext.padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                // 댓글은 YouTube 아이패드처럼 오른쪽 칸에 (영상은 왼쪽에서 계속 재생)
                if showComments, let page = player.commentsPreview {
                    CommentsPanel(first: page, onClose: {
                        withAnimation(.easeInOut(duration: 0.25)) { showComments = false; commentsFull = false }
                    }, onDrag: { _ in }, onDragEnd: { dy in
                        if dy > 60 { withAnimation(.easeInOut(duration: 0.25)) { showComments = false; commentsFull = false } }
                    })
                    .id(player.current?.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                    .transition(.move(edge: .trailing))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, side)
        .padding(.top, 8)
    }

    private func info(_ item: VideoItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(showDescription ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture { showDescription.toggle() }
                // 내 미디어: 재생 설정(자막·음성·화질)은 제목 줄 끝에
                if JellyfinCatalog.isJellyfin(item.id) {
                    Button { showJFSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 21))
                            .frame(width: 36, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("재생 설정")
                    .sheet(isPresented: $showJFSettings) {
                        JellyfinPlaybackSettings(videoID: item.id)
                            .presentationDetents([.medium, .large])
                    }
                }
            }
            let channelName = player.watchInfo?.channelName.isEmpty == false ? player.watchInfo!.channelName : item.channel
            (Text(channelName).foregroundStyle(.primary).fontWeight(.semibold)
             + Text([player.watchInfo?.subscriberText, item.views, item.published]
                    .compactMap { $0 }.map { "  " + $0 }.joined()))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .contentShape(Rectangle())
                .onTapGesture { openChannel() }
            // YouTube처럼 한 줄에: 채널 사진 · 구독 ……… 저장 · 다운로드 · 자동재생 · 공유 (아이콘만)
            // 내 미디어 영상은 이 줄 없음 (설정은 제목 줄 끝)
            if !JellyfinCatalog.isJellyfin(item.id) {
            HStack(spacing: 10) {
                // 채널 사진을 누르면 채널 화면 (내 미디어 영상은 채널이 없어 숨김)
                if !JellyfinCatalog.isJellyfin(item.id) {
                    Button { openChannel() } label: {
                        AvatarView(url: player.watchInfo?.channelAvatar ?? item.channelThumbnail, size: 36)
                    }
                    .buttonStyle(.plain)
                }
                if player.watchInfo != nil {
                    let on = player.isSubscribedToCurrent
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { player.toggleSubscribe() }
                    } label: {
                        Label(on ? "구독중" : "구독", systemImage: on ? "bell" : "")
                            .labelStyle(SubscribeLabelStyle(showIcon: on))
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .foregroundStyle(on ? Color.primary : Color(.systemBackground))
                            .background(on ? Color(.tertiarySystemFill) : Color.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 16)
                iconActions(item)
            }
            .padding(.top, 8)
            }
        }
        .padding(.horizontal, 14)
    }

    private func openChannel() {
        guard let info = player.watchInfo else { return }
        navPath.append(ChannelRoute(id: info.channelID, name: info.channelName, avatar: info.channelAvatar))
    }

    /// YouTube처럼 「댓글 1.2만」 + 첫 댓글 한 줄. 누르면 전체 댓글 창
    @ViewBuilder
    private var commentsCard: some View {
        if let page = player.commentsPreview, let first = page.comments.first {
            Button { withAnimation(.easeInOut(duration: 0.25)) { showComments = true } } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("댓글").font(.subheadline.weight(.semibold))
                        if let count = page.countText?.replacingOccurrences(of: "댓글", with: "")
                            .replacingOccurrences(of: "개", with: "").trimmingCharacters(in: .whitespaces) {
                            Text(count).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 8) {
                        AvatarView(url: first.avatar, size: 24)
                        Text(first.text)
                            .font(.footnote)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
        }
    }

    private func actions(_ item: VideoItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                pill(library.isInVideoFolder(item) ? "저장됨" : "저장",
                     icon: library.isInVideoFolder(item) ? "checkmark.circle.fill" : "plus.circle") {
                    showSave = true
                }
                // 다운로드: 영상(소리 포함) 또는 음원만
                Button { showDownload = true } label: {
                    DownloadPillLabel(id: item.id)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .confirmationDialog("다운로드", isPresented: $showDownload, titleVisibility: .visible) {
                    downloadButtons(item)
                } message: {
                    Text("받아 두면 인터넷 없이 재생할 수 있어요. 보관함 → 오프라인 저장에서 볼 수 있습니다.")
                }
                pill("자동재생", icon: "infinity", isOn: player.autoplay) {
                    player.autoplay.toggle()
                }
                ShareLink(item: item.shareURL) {
                    pillLabel("공유", icon: "square.and.arrow.up", isOn: false)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
        }
    }

    private func iconActions(_ item: VideoItem) -> some View {
        let saved = library.isInVideoFolder(item)
        // 내 미디어(Jellyfin) 영상은 YouTube 전용인 다운로드·공유를 숨긴다
        let isJF = JellyfinCatalog.isJellyfin(item.id)
        return HStack(spacing: 2) {
            // 좋아요 (YouTube 영상만)
            if !isJF {
                let liked = player.isLikedCurrent
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(duration: 0.25)) { player.toggleLike() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .font(.system(size: 19, weight: .regular))
                            .symbolEffect(.bounce, value: liked)
                    }
                    .foregroundStyle(Color.primary)
                    .frame(minWidth: 38, minHeight: 38)
                    .padding(.horizontal, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(liked ? "좋아요 취소" : "좋아요")
            }
            iconButton(saved ? "checkmark.circle.fill" : "plus.circle", label: "저장") { showSave = true }
            // 다운로드: 영상(소리 포함) 또는 음원만
            if !isJF {
                Button { showDownload = true } label: {
                    DownloadIconLabel(id: item.id).frame(width: 38, height: 38).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("다운로드")
                .confirmationDialog("다운로드", isPresented: $showDownload, titleVisibility: .visible) {
                    downloadButtons(item)
                } message: {
                    Text("받아 두면 인터넷 없이 재생할 수 있어요.")
                }
                .sheet(isPresented: $showSavedDownloads) {
                    NavigationStack {
                        SavedScreen(initial: .downloads)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button { showSavedDownloads = false } label: { Image(systemName: "xmark") }
                                        .accessibilityLabel("닫기")
                                }
                            }
                            .navigationDestination(for: FolderRef.self) { ref in FolderDetailView(ref: ref) }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .onChange(of: player.current?.id) { _, _ in showSavedDownloads = false }
                }
                .alert("다운로드한 파일을 삭제할까요?", isPresented: Binding(
                    get: { pendingDeleteFile != nil }, set: { if !$0 { pendingDeleteFile = nil } }
                ), presenting: pendingDeleteFile) { file in
                    Button("삭제", role: .destructive) { DownloadManager.shared.delete(file) }
                    Button("취소", role: .cancel) {}
                } message: { _ in
                    Text("기기에서 지워져요. 다시 보려면 다시 받아야 해요.")
                }
            }
            // 켜짐은 빨강으로 (플레이어 컨트롤엔 흰색 틴트가 걸려 accentColor가 흰색으로 해석돼 꺼짐과 구분이 안 됨)
            iconButton("infinity", label: "자동재생", tint: player.autoplay ? .red : nil) {
                player.autoplay.toggle()
            }

            if !isJF {
                ShareLink(item: item.shareURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 19, weight: .regular))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("공유")
            }
        }
    }

    private func iconButton(_ icon: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func downloadButtons(_ item: VideoItem) -> some View {
        let downloads = DownloadManager.shared
        ForEach([DownloadKind.video, .audio], id: \.self) { kind in
            let title = kind == .video ? "영상 (소리 포함, 720p)" : "음원만 (m4a)"
            if let file = downloads.file(item.id, kind) {
                Button("\(kind.label) · 저장된 위치로 이동") { _ = file; showSavedDownloads = true }
            } else if downloads.isDownloading(item.id, kind) {
                Button("\(kind.label) 다운로드 취소", role: .destructive) { downloads.cancel(item.id, kind) }
            } else {
                Button(title) { downloads.start(item, kind: kind) }
            }
        }
    }

    private func pill(_ title: String, icon: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(title, icon: icon, isOn: isOn) }
            .buttonStyle(.plain)
    }

    private func pillLabel(_ title: String, icon: String, isOn: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(isOn ? Color(.systemBackground) : .primary)
            .background(isOn ? Color.primary : Color(.tertiarySystemFill), in: Capsule())
    }

    private var upNext: some View {
        VStack(alignment: .leading, spacing: 12) {
            let isJF = JellyfinCatalog.isJellyfin(player.current?.id ?? "")
            if player.isQueueMode || isJF {
                Text(player.isQueueMode ? "재생목록" : "다음에 볼 것")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
            } else {
                relatedChips
            }
            let list = player.isQueueMode ? player.queue : NotInterested.shared.filter(Blocklist.shared.filter(filteredRelated))
            if list.isEmpty && !isJF {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
            if player.isQueueMode {
                ForEach(list) { item in
                    VideoRow(item: item, expand: true, queue: player.queue)
                        .padding(.horizontal, 14)
                }
            } else if isJF {
                // 내 미디어: 다음에 볼 것을 포스터 격자로
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 12, alignment: .top)], spacing: 16) {
                    ForEach(list) { item in
                        Button { player.play(item) } label: { UpNextPoster(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            } else {
                // YouTube처럼: 다음 영상은 홈 피드와 같은 큰 카드로, 내릴수록 끝없이
                // 아이패드처럼 넓은 화면은 여러 열로
                LazyVGrid(columns: sizeClass == .regular
                          ? [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)]
                          : [GridItem(.flexible())], spacing: 18) {
                    ForEach(list) { item in
                        VideoCard(item: item)
                            .onAppear {
                                // 필터로 일부만 보일 때도 끝에 닿으면 전체 목록을 더 불러온다
                                let anchor = item.id == list.last?.id ? (player.related.last ?? item) : item
                                player.loadMoreRelatedIfNeeded(current: anchor)
                            }
                    }
                }
                .padding(.horizontal, sizeClass == .regular ? 16 : 0)
            }
        }
        .onChange(of: player.current?.id) { _, _ in
            navPath = NavigationPath()
            relatedFilter = 0
            showComments = false
            commentsFull = false
        }
    }

    /// YouTube처럼 다음 영상 위의 필터: 모두 / 이 채널 / 관련 콘텐츠(다른 채널)
    private var filteredRelated: [VideoItem] {
        guard let channel = player.current?.channel, !channel.isEmpty else { return player.related }
        switch relatedFilter {
        case 1: return player.related.filter { $0.channel == channel }
        case 2: return player.related.filter { $0.channel != channel }
        default: return player.related
        }
    }

    private var relatedChips: some View {
        let channel = player.current?.channel ?? ""
        let titles = channel.isEmpty ? ["모두"] : ["모두", "\(channel) 제공", "관련 콘텐츠"]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(titles.indices, id: \.self) { index in
                    ChipButton(title: titles[index], isOn: index == relatedFilter) {
                        relatedFilter = index
                    }
                }
            }
            .padding(.horizontal, 14)
        }
    }
}

// MARK: - 영상 + 컨트롤 영역

struct PlayerStage: View {
    let fullscreen: Bool
    /// 세로 화면에서 정해 준 높이 (nil이면 영상 비율대로)
    var height: CGFloat? = nil
    /// 처음 크기(가장 큰 상태)인지 — 줄어드는 중에는 영상이 잘리지 않게 전부 보여 준다
    var expanded = true
    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var clock = PlayerManager.shared.clock
    @State private var showControls = true
    @State private var scrubTime: Double?
    @State private var hideTask: Task<Void, Never>?
    /// 미디어 전체화면 맞춤: 0 원본 비율 · 1 화면 채우기(기본) · 2 확대(영화 속 검은 띠까지)
    @AppStorage("mediaFit") private var mediaFit = 1

    // 더블탭 탐색 피드백
    @State private var seekAmount = 0
    @State private var seekForward = true
    @State private var seekTask: Task<Void, Never>?

    /// 키즈에서 시작한 재생의 같은 피드 다른 영상들 (현재 영상 제외)
    private var otherKids: [VideoItem] {
        player.queue.filter { $0.id != player.current?.id }
    }

    /// 키즈 전체화면에서 하단 추천 썸네일 줄을 보여줄지
    private var showsKidsRow: Bool {
        fullscreen && player.isKids && !player.audioOnly && !otherKids.isEmpty
    }

    private var kidsThumbnailRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(otherKids) { item in
                    Button {
                        // 다음 영상도 키즈 피드 안에서 이어지도록 큐를 유지한 채 재생
                        player.play(item, expand: false)
                        scheduleHide()
                    } label: {
                        ZStack(alignment: .bottomTrailing) {
                            AsyncImage(url: item.bestThumbnail) { image in
                                image.resizable().scaledToFill()
                            } placeholder: { Color.white.opacity(0.12) }
                            .frame(width: 168, height: 95)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            if let d = item.duration, !d.isEmpty {
                                Text(d)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .padding(6)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 26)
        }
        .frame(height: 95)
        // 썸네일 줄을 스크롤하는 동안엔 컨트롤이 사라지지 않도록 자동숨김을 멈췄다가, 손을 떼면 다시 예약
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { _ in hideTask?.cancel() }
                .onEnded { _ in scheduleHide() }
        )
    }

    /// 재생 화면 비율: 가로 영상은 16:9, 세로 영상(직캠 등)은 YouTube처럼 더 길게 — 최대 2:3 (세로가 가로의 1.5배)
    private var stageAspect: CGFloat {
        if player.audioOnly { return 16 / 9 }
        return min(16 / 9, max(player.videoAspect, 0.65))
    }

    /// 세로 영상은 YouTube처럼 가로를 꽉 채우고 위아래를 살짝 잘라낸다 (전체화면에선 전부 보이게)
    private var fillsStage: Bool {
        !fullscreen && !player.audioOnly && player.videoAspect < 0.9 && expanded
    }

    var body: some View {
        ZStack {
            Color.black

            if player.audioOnly, let item = player.current {
                audioArtwork(item)
            } else {
                // 미디어 영상은 전체화면에서 설정대로 화면을 채운다 (기기 비율에 맞춰)
                let fit = fullscreen && JellyfinCatalog.isJellyfin(player.current?.id ?? "") ? mediaFit : 0
                GeometryReader { g in
                    let screen = g.size.width / max(g.size.height, 1)
                    VideoSurface(manager: player, gravity: fillsStage || fit > 0 ? .resizeAspectFill : .resizeAspect)
                        // 확대: 2.39:1 영화의 위아래 검은 띠까지 화면 밖으로
                        .scaleEffect(fit == 2 ? max(1, 2.39 / max(screen, 0.1)) : 1)
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                        .animation(.easeInOut(duration: 0.25), value: fit)
                }
            }

            // 영상 로딩 중에는 썸네일을 먼저 보여줘서 체감 지연을 줄임
            if player.isLoading, !player.audioOnly, let item = player.current {
                AsyncImage(url: item.bestThumbnail) { image in
                    image.resizable().scaledToFit()
                } placeholder: { Color.black }
                .overlay(Color.black.opacity(0.25))
                .allowsHitTesting(false)
            }

            // 내 미디어 글자 자막 (재생 시간에 맞춰 앱이 직접 그림)
            SubtitleOverlay(subtitles: player.subtitles, fullscreen: fullscreen)
                .allowsHitTesting(false)

            tapZones

            if seekAmount > 0 { seekFeedback }

            if player.isLoading {
                ProgressView().tint(.white).controlSize(.large).allowsHitTesting(false)
            }

            if let message = player.errorMessage {
                errorView(message)
            } else if showControls {
                controls.transition(.opacity)
            }

            // 키즈 보호: 얼굴이 너무 가까우면 어둡게 + 안내, 종료 1분 전 배너
            KidsProximityOverlay()
            KidsTimeBanner()

        }
        .stageFrame(fullscreen, aspect: stageAspect, height: height)
        .clipped()
        .environment(\.colorScheme, .dark)
        .onAppear { scheduleHide() }
        // 재생이 실제로 시작되면(로딩이 끝나면) 자동숨김 타이머를 그때부터 다시 건다.
        // 미러링·버퍼링으로 재생이 잠깐 멈췄다 이어질 때도 컨트롤이 그대로 남지 않도록
        .onChange(of: player.isPlaying) { _, playing in
            if playing { scheduleHide() }
        }
        .onChange(of: player.userPaused) { _, paused in
            if paused { hideTask?.cancel() } else { scheduleHide() }
        }
    }

    // MARK: 좌/우 반쪽 터치 영역 — 한 번: 컨트롤 표시, 두 번: 10초 이동

    private var tapZones: some View {
        HStack(spacing: 0) {
            zone(forward: false)
            zone(forward: true)
        }
    }

    private func zone(forward: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { doubleTap(forward: forward) }
            .onTapGesture {
                if seekAmount > 0 {
                    doubleTap(forward: forward) // 연속 탭은 계속 누적
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                    scheduleHide()
                }
            }
    }

    private func doubleTap(forward: Bool) {
        if seekAmount > 0 && seekForward != forward { seekAmount = 0 }
        seekForward = forward
        withAnimation(.easeOut(duration: 0.15)) { seekAmount += 10 }
        withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
        player.skip(by: forward ? 10 : -10)

        seekTask?.cancel()
        seekTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { seekAmount = 0 }
        }
    }

    private var seekFeedback: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                if seekForward { Spacer(minLength: 0) }
                ZStack {
                    Ellipse()
                        .fill(.white.opacity(0.18))
                        .frame(width: geo.size.width * 0.9, height: geo.size.height * 1.6)
                        .offset(x: seekForward ? geo.size.width * 0.25 : -geo.size.width * 0.25)
                    VStack(spacing: 6) {
                        Image(systemName: seekForward ? "forward.fill" : "backward.fill")
                            .font(.title3)
                        Text("\(seekAmount)초")
                            .font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                }
                .frame(width: geo.size.width / 2, height: geo.size.height)
                .clipped()
                if !seekForward { Spacer(minLength: 0) }
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: 컨트롤

    private var controls: some View {
        ZStack {
            Color.black.opacity(0.4).allowsHitTesting(false)

            VStack {
                HStack {
                    Button {
                        if fullscreen { player.setFullscreen(false) } else { player.isExpanded = false }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 17, weight: .semibold))
                            .plainIcon(size: 38)
                    }
                    Spacer()
                    // YouTube 자막(CC) 켜기/끄기 — 자막이 있는 영상에서만
                    if player.hasCaptions {
                        Button { player.captionsOn.toggle(); scheduleHide() } label: {
                            Image(systemName: player.captionsOn ? "captions.bubble.fill" : "captions.bubble")
                                .font(.system(size: 16, weight: .medium))
                                .plainIcon(size: 38)
                        }
                        .accessibilityLabel(player.captionsOn ? "자막 끄기" : "자막 켜기")
                    }
                    // 오디오 전용 버튼은 없앴다 (음악 탭에서 쓰다 넘어온 경우에만 끌 수 있게 남김)
                    if player.audioOnly {
                        Button { player.setAudioOnly(false) } label: {
                            Image(systemName: "headphones.circle.fill")
                                .font(.system(size: 16, weight: .medium))
                                .plainIcon(size: 38)
                        }
                    }
                    Button { player.stop() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .plainIcon(size: 38)
                    }
                }
                .padding(.horizontal, fullscreen ? 28 : 10)
                .padding(.top, fullscreen ? 16 : 10)
                Spacer()
            }

            if !player.isLoading {
                HStack(spacing: fullscreen ? 64 : 40) {
                    Button { player.skip(by: -10); scheduleHide() } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: 26, weight: .regular))
                            .plainIcon(size: 48)
                    }
                    Button { player.togglePlayPause(); scheduleHide() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 40, weight: .regular))
                            .contentTransition(.symbolEffect(.replace))
                            .plainIcon(size: 66)
                    }
                    Button { player.skip(by: 10); scheduleHide() } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: 26, weight: .regular))
                            .plainIcon(size: 48)
                    }
                }
            }

            VStack(spacing: 2) {
                Spacer()
                HStack(alignment: .center) {
                    Text("\(formatTime(scrubTime ?? player.currentTime)) / \(formatTime(player.duration))")
                        .font(.caption.monospacedDigit().weight(.medium))
                    if player.sourceKind == "limited-360p" && !player.audioOnly {
                        // YouTube가 이 영상의 고화질을 앞부분만 허용 → 끝까지 재생되는 360p로 재생 중
                        Text("360p · YouTube 제한")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.2), in: Capsule())
                    }
                    Spacer()
                    Button { player.setFullscreen(!fullscreen) } label: {
                        Image(systemName: fullscreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            // 터치 영역을 키우고 재생바와 떨어뜨려 오클릭을 줄인다
                            .frame(width: 48, height: 40)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, fullscreen ? 28 : 10)
                // 확대 아이콘·시간 줄을 재생바에서 띄워, 재생바를 집으려다 버튼이 눌리지 않게 한다
                .padding(.bottom, fullscreen ? 12 : 6)
                Scrubber(current: player.currentTime, duration: player.duration) { time in
                    scrubTime = time
                    if time == nil { scheduleHide() } else { hideTask?.cancel() }
                } onCommit: { time in
                    player.seek(to: time)
                }
                .padding(.horizontal, fullscreen ? 26 : 6)
                // YouTube처럼 재생바를 화면 맨 아래에서 띄워 올린다. 맨 밑이면 홈 인디케이터·화면 가장자리와
                // 겹쳐 손가락으로 집기 어려웠다 (전체화면은 넉넉히, 작은 화면도 살짝).
                // 키즈 추천 줄이 아래에 붙을 땐 재생바를 그 바로 위에 둔다
                .padding(.bottom, showsKidsRow ? 6 : (fullscreen ? 44 : 8))

                // 키즈 전체화면: 컨트롤이 보일 때 하단에 같은 키즈 피드의 다른 영상 썸네일
                if showsKidsRow {
                    kidsThumbnailRow
                        .padding(.bottom, 12)
                }
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain) // iOS 26 기본 버튼 모양(원형 배경) 없이 아이콘만
    }

    private func audioArtwork(_ item: VideoItem) -> some View {
        ZStack {
            AsyncImage(url: item.bestThumbnail) { image in
                image.resizable().scaledToFill().blur(radius: 30).opacity(0.6)
            } placeholder: { Color.black }
            AsyncImage(url: item.bestThumbnail) { image in
                image.resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(radius: 12)
                    .padding(.vertical, 28)
            } placeholder: { Color.clear }
        }
        .clipped()
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle").font(.title2)
            Text(message).font(.caption).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("다시 시도") { player.retry() }
                    .buttonStyle(.bordered)
                Button("닫기") { player.stop() }
                    .buttonStyle(.bordered)
            }
        }
        .foregroundStyle(.white)
        .padding()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard showControls else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            // 스크럽 중이거나 사용자가 직접 일시정지한 경우만 계속 표시.
            // 로딩·버퍼링(isPlaying이 거짓이어도 userPaused는 거짓)일 땐 숨긴다 →
            // 재생 시작·버퍼링 복구 때 isPlaying 변화로 다시 예약되어 결국 숨겨진다
            guard !Task.isCancelled, scrubTime == nil, !player.userPaused else { return }
            withAnimation(.easeInOut(duration: 0.25)) { showControls = false }
        }
    }
}

private extension View {
    @ViewBuilder
    func stageFrame(_ fullscreen: Bool, aspect: CGFloat, height: CGFloat? = nil) -> some View {
        if fullscreen {
            self.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let height {
            self.frame(maxWidth: .infinity).frame(height: height)
        } else {
            self.aspectRatio(aspect, contentMode: .fit)
                .animation(.easeInOut(duration: 0.25), value: aspect)
        }
    }
}

// MARK: - 얇은 진행 막대 (드래그로 탐색)
//
// SwiftUI DragGesture는 스크롤 뷰나 다른 제스처에 의해 취소되면 "손 뗌(onEnded)"이 오지 않아
// 이동 명령이 전달되지 않는다. 그래서 끝·취소를 반드시 알려주는 UIKit 제스처로 처리한다.

struct Scrubber: View {
    let current: Double
    let duration: Double
    var tint: Color = .white
    var onScrub: (Double?) -> Void
    var onCommit: (Double) -> Void

    var body: some View {
        ScrubberSlider(current: current, duration: duration, tint: UIColor(tint), onScrub: onScrub, onCommit: onCommit)
            .frame(height: 30)
    }
}

/// 그리기 전용 슬라이더 (터치는 ScrubberTouchView가 받는다)
private final class ThinSlider: UISlider {
    var isScrubbing = false {
        didSet {
            guard isScrubbing != oldValue else { return }
            isHighlighted = isScrubbing
            setNeedsLayout()
        }
    }

    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        let height: CGFloat = isScrubbing ? 6 : 3
        return CGRect(x: bounds.minX, y: bounds.midY - height / 2, width: bounds.width, height: height)
    }
}

/// iOS 26의 UISlider는 touchUp → valueChanged → touchDown 처럼 이벤트 순서를 뒤집어 보내는 경우가 있다.
/// 그러면 손을 떼도 이동이 호출되지 않고 시간 표시만 끌던 값에 멈춘다 (소리는 계속 나옴).
/// 그래서 슬라이더 이벤트를 쓰지 않고, 시작·이동·끝 순서가 보장되는 제스처 하나로 처리한다.
private final class ScrubberTouchView: UIView {
    let slider = ThinSlider()

    override init(frame: CGRect) {
        super.init(frame: frame)
        slider.isUserInteractionEnabled = false
        slider.frame = bounds
        slider.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(slider)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // 막대 근처를 넓게 잡아도 반응하도록
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -6, dy: -12).contains(point)
    }
}

private struct ScrubberSlider: UIViewRepresentable {
    let current: Double
    let duration: Double
    let tint: UIColor
    let onScrub: (Double?) -> Void
    let onCommit: (Double) -> Void

    private static let dotSize: CGFloat = 12

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ScrubberTouchView {
        let view = ScrubberTouchView()
        let slider = view.slider
        slider.minimumValue = 0
        slider.minimumTrackTintColor = tint
        slider.maximumTrackTintColor = tint.withAlphaComponent(0.3)
        slider.setThumbImage(Self.dot(Self.dotSize, tint), for: .normal)
        slider.setThumbImage(Self.dot(18, tint), for: .highlighted)
        // 누르는 즉시 시작하는 제스처: 탭(그 위치로 이동)과 드래그를 모두 처리
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ view: ScrubberTouchView, context: Context) {
        context.coordinator.parent = self
        let slider = view.slider
        slider.maximumValue = Float(max(duration, 1))
        if !slider.isScrubbing {
            slider.value = Float(min(max(current, 0), max(duration, 1)))
        }
    }

    private static func dot(_ size: CGFloat, _ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            color.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ScrubberSlider
        /// 동그라미를 잡았을 때 손가락과 동그라미 중심의 차이 (잡는 순간 튀지 않도록)
        private var grabOffset: CGFloat = 0

        init(_ parent: ScrubberSlider) { self.parent = parent }

        @objc func pressed(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view as? ScrubberTouchView else { return }
            let slider = view.slider
            let inset = ScrubberSlider.dotSize / 2
            let usable = view.bounds.width - inset * 2
            guard usable > 0 else { return }
            let x = gesture.location(in: view).x

            switch gesture.state {
            case .began:
                let range = max(slider.maximumValue - slider.minimumValue, 1)
                let thumbX = inset + CGFloat((slider.value - slider.minimumValue) / range) * usable
                grabOffset = abs(x - thumbX) <= 22 ? thumbX - x : 0
                slider.isScrubbing = true
                move(slider, x: x, inset: inset, usable: usable)
            case .changed:
                move(slider, x: x, inset: inset, usable: usable)
            case .ended, .cancelled, .failed:
                guard slider.isScrubbing else { return }
                slider.isScrubbing = false
                parent.onCommit(Double(slider.value))
                parent.onScrub(nil)
            default:
                break
            }
        }

        private func move(_ slider: ThinSlider, x: CGFloat, inset: CGFloat, usable: CGFloat) {
            let ratio = Float(min(max((x + grabOffset - inset) / usable, 0), 1))
            slider.value = slider.minimumValue + ratio * (slider.maximumValue - slider.minimumValue)
            parent.onScrub(Double(slider.value))
        }
    }
}

// MARK: - 미니 플레이어 (탭바 위에 떠 있는 유리 캡슐)

struct MiniPlayerView: View {
    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var clock = PlayerManager.shared.clock

    var body: some View {
        if let item = player.current {
            HStack(spacing: 10) {
                Group {
                    if player.audioOnly || player.isExpanded {
                        AsyncImage(url: item.bestThumbnail) { image in
                            image.resizable().scaledToFill()
                        } placeholder: { Color.black }
                    } else {
                        VideoSurface(manager: player)
                    }
                }
                // 조금 더 두꺼운 막대: 영상이 잘 보이도록 크게
                .frame(width: 104, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(item.channel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)

                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .regular))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 42, height: 44)
                        .contentShape(Rectangle())
                }
                Button { withAnimation { player.stop() } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .regular))
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .foregroundStyle(.primary)
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                GeometryReader { geo in
                    Capsule()
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: player.duration > 0 ? geo.size.width * min(player.currentTime / player.duration, 1) : 0,
                               height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 22)
            }
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .glass(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .onTapGesture { player.isExpanded = true }
            .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? 520 : .infinity)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

private extension View {
    /// 배경 없이 아이콘만 (밝은 영상 위에서도 보이도록 옅은 그림자)
    func plainIcon(size: CGFloat) -> some View {
        self.frame(width: size, height: size)
            .contentShape(Rectangle())
            .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
    }
}

// MARK: - 구독 버튼 라벨 (구독중일 때만 종 아이콘)

struct SubscribeLabelStyle: LabelStyle {
    let showIcon: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if showIcon { configuration.icon }
            configuration.title
        }
    }
}

// MARK: - 댓글 창 (영상 아래)

struct CommentsPanel: View {
    let first: CommentPage
    var onClose: () -> Void
    /// 상단바를 위/아래로 끄는 중 (위로 올리면 화면 전체, 내리면 원래 크기·닫기)
    var onDrag: (CGFloat) -> Void = { _ in }
    var onDragEnd: (CGFloat) -> Void = { _ in }
    /// 이 댓글이 달린 영상 (쇼츠에서 열 때). 없으면 지금 재생 중인 영상
    var video: VideoItem? = nil

    // 다른 파일(쇼츠)에서도 만들 수 있게 직접 만든 init (private 상태값 때문에 자동 init은 파일 안에서만 보인다)
    init(first: CommentPage, onClose: @escaping () -> Void,
         onDrag: @escaping (CGFloat) -> Void = { _ in },
         onDragEnd: @escaping (CGFloat) -> Void = { _ in },
         video: VideoItem? = nil) {
        self.first = first
        self.onClose = onClose
        self.onDrag = onDrag
        self.onDragEnd = onDragEnd
        self.video = video
    }
    @EnvironmentObject private var account: AccountStore
    @State private var comments: [Comment] = []
    @State private var next: String?
    @State private var loading = false
    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?
    @State private var showLogin = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 36, height: 5).padding(.top, 6)
                HStack {
                    Text("댓글").font(.headline)
                    if let count = first.countText?.replacingOccurrences(of: "댓글", with: "")
                        .replacingOccurrences(of: "개", with: "").trimmingCharacters(in: .whitespaces) {
                        Text(count).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { onDrag($0.translation.height) }
                    .onEnded { v in
                        if v.translation.height > 60 { typing = false }
                        onDragEnd(v.translation.height)
                    }
            )
            Divider()

            // List 대신 ScrollView: 답글을 펼칠 때 아래 댓글들이 자연스럽게 밀려 내려간다
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(comments) { c in
                        CommentRow(comment: c)
                            .onAppear { if c.id == comments.last?.id { Task { await loadMore() } } }
                    }
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            // 목록 맨 위에서 아래로 더 당기면 닫는다
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top < -90
            } action: { _, pulled in
                if pulled { typing = false; onDragEnd(100) }
            }

            Divider()
            composer
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .onChanged { v in if v.translation.height > 0 { onDrag(v.translation.height) } }
                        .onEnded { v in
                            if v.translation.height > 60 { typing = false }
                            onDragEnd(v.translation.height > 0 ? v.translation.height : 0)
                        }
                )
        }
        .onAppear {
            if comments.isEmpty {
                comments = first.comments
                next = first.next
            }
        }
        .sheet(isPresented: $showLogin) { LoginView() }
    }

    @ViewBuilder
    private var composer: some View {
        if account.isLoggedIn {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    AvatarView(url: account.avatar, size: 30)
                    TextField("댓글 추가...", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($typing)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18))
                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button { Task { await send() } } label: {
                            if sending { ProgressView() } else {
                                Image(systemName: "paperplane.fill").font(.system(size: 18))
                            }
                        }
                        .disabled(sending || first.createParams == nil)
                    }
                }
                if let sendError {
                    Text(sendError).font(.caption).foregroundStyle(.red)
                } else if first.createParams == nil {
                    Text("이 영상은 댓글을 쓸 수 없어요.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        } else {
            Button { showLogin = true } label: {
                HStack {
                    Image(systemName: "person.crop.circle")
                    Text("댓글을 쓰려면 YouTube 계정으로 로그인하세요")
                    Spacer()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let params = first.createParams else { return }
        sending = true
        sendError = nil
        defer { sending = false }
        do {
            try await InnerTubeClient.shared.postComment(text, params: params)
            if let video = video ?? PlayerManager.shared.current { CommentLog.shared.add(video, text) }
            comments.insert(Comment(id: UUID().uuidString, author: account.handle ?? account.name ?? "나",
                                    avatar: account.avatar, text: text, published: "방금 전"), at: 0)
            draft = ""
            typing = false
        } catch {
            sendError = "댓글을 올리지 못했어요. 잠시 후 다시 시도해 주세요."
        }
    }

    private func loadMore() async {
        guard !loading, let token = next else { return }
        loading = true
        defer { loading = false }
        guard let page = try? await InnerTubeClient.shared.comments(token) else { return }
        let known = Set(comments.map(\.id))
        comments.append(contentsOf: page.comments.filter { !known.contains($0.id) })
        next = page.next
    }
}

struct CommentRow: View {
    let comment: Comment
    var isReply = false
    @State private var expanded = false
    @State private var showReplies = false
    @State private var replies: [Comment] = []
    @State private var repliesNext: String?
    @State private var loadingReplies = false
    @State private var loadedOnce = false
    /// 눌렀는데 아직 답글을 받는 중 — 받는 대로 자연스럽게 펼친다 (로딩 화면 없이)
    @State private var pendingExpand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(url: comment.avatar, size: isReply ? 26 : 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text([comment.author, comment.published].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(comment.text)
                        .font(.subheadline)
                        .lineLimit(expanded ? nil : 5)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { expanded.toggle() }
                    HStack(spacing: 6) {
                        Image(systemName: "hand.thumbsup")
                        if let likes = comment.likes { Text(likes) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
            }

            // 답글(대댓글): YouTube처럼 댓글 아래 한 칸 띄워서
            if let count = comment.replies, comment.repliesToken != nil {
                Button(action: toggleReplies) {
                    HStack(spacing: 6) {
                        ZStack {
                            if pendingExpand {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "chevron.down")
                                    .rotationEffect(.degrees(showReplies ? 180 : 0))
                            }
                        }
                        .frame(width: 14)
                        Text("답글 \(count)개")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 36)
                .padding(.top, 6)
            }

            // YouTube처럼: 버튼 아래로 답글 영역이 위에서부터 펼쳐져 내려온다 (높이 0 → 원래 높이, 위쪽 기준으로 잘라 보여 줌)
            if loadedOnce {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(replies) { r in
                        CommentRow(comment: r, isReply: true)
                    }
                    if let next = repliesNext {
                        Button { Task { await loadReplies(next, expandAfter: false) } } label: {
                            HStack(spacing: 6) {
                                if loadingReplies { ProgressView().controlSize(.mini) }
                                else { Image(systemName: "arrow.turn.down.right") }
                                Text("답글 더보기")
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .disabled(loadingReplies)
                    }
                }
                .padding(.leading, 46)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: showReplies ? nil : 0, alignment: .top)
                .clipped()
                .opacity(showReplies ? 1 : 0)
                .allowsHitTesting(showReplies)
            }
        }
        .padding(.vertical, isReply ? 0 : 8)
        // 화면에 보이면 답글 첫 페이지를 미리 받아 둔다 → 누르면 바로 펼쳐짐
        .task {
            if !isReply, comment.repliesToken != nil, !loadedOnce {
                try? await Task.sleep(nanoseconds: 300_000_000)
                await loadReplies(comment.repliesToken, expandAfter: false)
            }
        }
    }

    private func toggleReplies() {
        if showReplies {
            withAnimation(.easeInOut(duration: 0.25)) { showReplies = false }
        } else if loadedOnce {
            withAnimation(.easeInOut(duration: 0.3)) { showReplies = true }
        } else {
            pendingExpand = true
            if !loadingReplies { Task { await loadReplies(comment.repliesToken, expandAfter: true) } }
        }
    }

    private func loadReplies(_ token: String?, expandAfter: Bool) async {
        guard let token, !loadingReplies else { return }
        loadingReplies = true
        let page = try? await InnerTubeClient.shared.comments(token)
        loadingReplies = false
        guard let page else { pendingExpand = false; return }
        let known = Set(replies.map(\.id)).union([comment.id])
        let fresh = page.comments.filter { !known.contains($0.id) }
        withAnimation(.easeInOut(duration: 0.3)) {
            replies.append(contentsOf: fresh)
            repliesNext = page.next
            loadedOnce = true
            if pendingExpand || expandAfter {
                showReplies = true
                pendingExpand = false
            }
        }
    }
}

/// 다운로드 아이콘 (받는 중이면 진행 고리)
struct DownloadIconLabel: View {
    @ObservedObject private var downloads = DownloadManager.shared
    let id: String

    var body: some View {
        if let p = downloads.anyProgress(id) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2.5)
                Circle().trim(from: 0, to: CGFloat(p)).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 20, height: 20)
        } else {
            let done = downloads.file(id, .video) != nil || downloads.file(id, .audio) != nil
            Image(systemName: done ? "checkmark.circle.fill" : "arrow.down.circle")
                .font(.system(size: 20, weight: .regular))
        }
    }
}

// MARK: - 내 미디어(Jellyfin) 재생 설정: 자막 · 음성 · 화질

struct JellyfinPlaybackSettings: View {
    let videoID: String
    @Environment(\.dismiss) private var dismiss
    @State private var quality = JFQuality.current
    @AppStorage("subtitleScale") private var subtitleScale: Double = 1.0
    @AppStorage("mediaFit") private var mediaFit = 1
    @State private var subOffset: Double = 0
    @State private var startOffset: Double = 0
    /// 위쪽 가로 탭: 자막 · 음성 · 화질 · 화면
    @State private var page = 0

    var body: some View {
        let choice = JellyfinCatalog.shared.choice(for: videoID)
        let hasAudio = (choice?.audioTracks.count ?? 0) > 1
        NavigationStack {
            VStack(spacing: 0) {
                Picker("설정", selection: $page) {
                    Text("자막").tag(0)
                    if hasAudio { Text("음성").tag(1) }
                    Text("화질 · \(quality.short)").tag(2)
                    Text("화면").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                List {
                    switch page {
                    case 3:
                        Section {
                            row("원본 비율 (전체가 보이게)", selected: mediaFit == 0) { mediaFit = 0; dismiss() }
                            row("화면 채우기 (가장자리가 조금 잘림)", selected: mediaFit == 1) { mediaFit = 1; dismiss() }
                            row("확대 (영화의 위아래 검은 띠까지 채움)", selected: mediaFit == 2) { mediaFit = 2; dismiss() }
                        } header: {
                            Text("전체화면에서 영상 크기")
                        } footer: {
                            Text("폰·아이패드 화면 비율에 맞춰 채워요. 바로 적용돼요.")
                        }
                    case 1:
                        Section("음성") {
                            ForEach(choice?.audioTracks ?? []) { t in
                                row(t.title, selected: choice?.audioIndex == t.index) { apply(audio: t.index) }
                            }
                        }
                    case 2:
                        Section {
                            ForEach(JFQuality.allCases) { q in
                                row(q.label, selected: quality == q) {
                                    JFQuality.current = q
                                    quality = q
                                    PlayerManager.shared.reloadKeepingPosition()
                                    dismiss()
                                }
                            }
                        } footer: {
                            Text("화질은 모든 미디어 영상에 적용돼요.")
                        }
                    default:
                        Section("자막 크기") {
                            Picker("자막 크기", selection: $subtitleScale) {
                                Text("작게").tag(0.8)
                                Text("보통").tag(1.0)
                                Text("크게").tag(1.3)
                                Text("아주 크게").tag(1.6)
                            }
                            .pickerStyle(.segmented)
                        }
                        if choice?.subtitleIndex != nil, choice?.subtitleIsText != false {
                            Section {
                                HStack(spacing: 8) {
                                    syncButton("-0.5") { shiftSub(-0.5) }
                                    syncButton("-0.1") { shiftSub(-0.1) }
                                    Text(offsetLabel)
                                        .font(.subheadline.monospacedDigit())
                                        .frame(maxWidth: .infinity)
                                        .lineLimit(1).minimumScaleFactor(0.7)
                                    syncButton("+0.1") { shiftSub(0.1) }
                                    syncButton("+0.5") { shiftSub(0.5) }
                                }
                                if subOffset != 0 {
                                    Button("싱크 초기화") { setSub(0) }
                                }
                            } header: {
                                Text("자막 싱크")
                            } footer: {
                                Text("자막이 말보다 늦게 나오면 - 쪽, 빨리 나오면 + 쪽을 누르세요. 바로 적용되고 이 작품에 기억돼요.")
                            }
                        }
                        Section {
                            row("끄기", selected: choice?.subtitleIndex == nil) { apply(subtitle: -1) }
                            ForEach(choice?.subtitleTracks ?? []) { t in
                                row(t.title, selected: choice?.subtitleIndex == t.index) { apply(subtitle: t.index) }
                            }
                        } header: {
                            Text("자막")
                        } footer: {
                            Text("처음 값은 Jellyfin 계정 설정(자막 모드·선호 언어)을 따릅니다.")
                        }
                    }
                }
            }
            .navigationTitle("재생 설정")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            subOffset = JellyfinCatalog.shared.subtitleOffset(videoID)
            startOffset = subOffset
        }
        .onDisappear {
            // 자막 싱크를 바꿨으면 진단 기록 (영상 위치마다 값이 다르면 어긋남이 점점 커지는 것)
            guard subOffset != startOffset else { return }
            PlaybackDiag.report("sub-offset", id: videoID, details: PlayerManager.shared.subtitleSyncDetails(offset: subOffset))
        }
    }

    private var offsetLabel: String {
        if abs(subOffset) < 0.05 { return "맞춤 없음" }
        let v = String(format: "%.1f초", abs(subOffset))
        return subOffset < 0 ? "자막 \(v) 빠르게" : "자막 \(v) 늦게"
    }

    private func syncButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(width: 46, height: 34)
                .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func shiftSub(_ delta: Double) { setSub(((subOffset + delta) * 10).rounded() / 10) }

    private func setSub(_ value: Double) {
        subOffset = value
        JellyfinCatalog.shared.setSubtitleOffset(videoID, value)
        PlayerManager.shared.subtitles.setOffset(value)
    }

    private func row(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }

    private func apply(audio: Int? = nil, subtitle: Int? = nil) {
        JellyfinCatalog.shared.setOverride(videoID, audio: audio, subtitle: subtitle)
        PlayerManager.shared.reloadKeepingPosition()
        dismiss()
    }
}

/// 자막 한 줄을 영상 아래쪽에 크게 (흰 글자 + 그림자 + 옅은 배경)
struct SubtitleOverlay: View {
    @ObservedObject var subtitles: SubtitleClock
    let fullscreen: Bool
    /// 자막 크기 (재생 설정에서 바꿈)
    @AppStorage("subtitleScale") private var scale: Double = 1.0

    var body: some View {
        VStack {
            Spacer()
            if let text = subtitles.text {
                Text(text)
                    .font(.system(size: (fullscreen ? 24 : 18) * scale, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 2, x: 0, y: 1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.horizontal, 16)
                    .padding(.bottom, fullscreen ? 36 : 14)
            }
        }
    }
}
