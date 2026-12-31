import SwiftUI

/// YouTube Kids 스타일 화면: 어린이용 API(youtubekids.com)의 콘텐츠만 보여준다.
struct KidsView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    typealias Age = InnerTubeClient.KidsAge

    private struct Category: Identifiable {
        let id: String
        let title: String
        let icon: String
        let color: Color
        let params: String?
    }

    private let categories: [Category] = [
        Category(id: "rec", title: "추천", icon: "star.fill", color: .orange, params: nil),
        Category(id: "show", title: "프로그램", icon: "tv.fill", color: .pink, params: "kgQCCAI="),
        Category(id: "music", title: "음악", icon: "music.note", color: .purple, params: "kgQCCAM="),
        Category(id: "learn", title: "학습", icon: "lightbulb.fill", color: .green, params: "kgQCCAQ="),
        Category(id: "explore", title: "탐험", icon: "globe.asia.australia.fill", color: .blue, params: "kgQCCAU="),
    ]

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("kidsAge") private var ageRaw = Age.younger.rawValue
    @State private var selected = "rec"
    @State private var items: [VideoItem] = []
    @State private var isLoading = false
    @State private var failed = false
    @State private var searching = false
    @State private var query = ""
    @State private var kidsSearched = ""
    @State private var kidsSuggestions: [String] = []
    @FocusState private var searchFocused: Bool

    /// 입력 중(아직 검색 전): 자동완성/최근 검색을 보여줄 때
    private var kidsTyping: Bool { searching && query != kidsSearched && !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var age: Age { Age(rawValue: ageRaw) ?? .younger }
    private var current: Category { categories.first { $0.id == selected } ?? categories[0] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if searching { searchField }
                    if searching && query.trimmingCharacters(in: .whitespaces).isEmpty {
                        kidsHistoryView
                    } else if kidsTyping {
                        kidsSuggestionsView
                    } else {
                        categoryBar
                        grid
                    }
                }
                .padding(.bottom, 20)
            }
            .revealHeaderOnScrollUp { header }
            .hidesTabBarOnScroll()
            .scrollDismissesKeyboard(.immediately)
            // 검색 중이거나 다른 카테고리 → 왼쪽 가장자리 스와이프로 「추천」
            .edgeSwipeBack(searching || selected != "rec") {
                if searching {
                    searching = false
                    query = ""
                    Task { await load() }
                } else {
                    selected = "rec"
                }
            }
            .background(
                LinearGradient(colors: [current.color.opacity(0.18), Color(.systemBackground)],
                               startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .animation(.easeInOut, value: selected)
            )
            .toolbar(.hidden, for: .navigationBar)
            .task(id: "\(selected)-\(ageRaw)") { await load() }
            // 입력 중 연관 검색어 미리 받기 (디바운스)
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard kidsTyping, !q.isEmpty else { kidsSuggestions = []; return }
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { return }
                kidsSuggestions = await InnerTubeClient.shared.suggestions(for: q)
            }
            // 새로고침 제스처가 끝나며 작업이 취소되지 않도록 별도 작업으로 실행
            .refreshable { await Task { await load() }.value }
        }
    }

    // MARK: 헤더 — 알록달록 로고 + 검색 + 나이 선택

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(Array("KIDS".enumerated()), id: \.offset) { index, letter in
                    Text(String(letter))
                        .foregroundStyle([Color.red, .orange, .green, .blue][index])
                }
            }
            .font(.system(size: 30, weight: .black, design: .rounded))
            .rotationEffect(.degrees(-3))
            Text("K-TUBE")
                .font(.system(size: 14, weight: .heavy, design: .rounded))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                // 스프링 바운스로 검색창이 꿀렁이던 것 → 부드러운 easeInOut
                withAnimation(.easeInOut(duration: 0.22)) { searching.toggle() }
                searchFocused = searching
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.blue, in: Circle())
            }
            Menu {
                Picker("나이", selection: $ageRaw) {
                    ForEach(Age.allCases) { a in
                        Label(a.label, systemImage: a.symbol).tag(a.rawValue)
                    }
                }
            } label: {
                // 원형 그라데이션 배경 + 흰 플랫 아이콘
                Image(systemName: age.symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(LinearGradient(colors: ageColors(age), startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: Circle())
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        // 고정 헤더 바 바닥에 검색·나이 아이콘이 붙지 않도록 아래 여백
        .padding(.bottom, 10)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("무엇을 볼까요?", text: $query)
                .font(.system(.title3, design: .rounded))
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { Task { await load() } }
            // 입력어 지우기 (주변 원형 배경 없이)
            if !query.isEmpty {
                Button {
                    query = ""
                    kidsSearched = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
        .background(Color(.secondarySystemBackground), in: Capsule())
        .overlay(Capsule().stroke(Color.blue.opacity(0.5), lineWidth: 2))
        .padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // 검색어/최근 검색을 눌러 바로 검색
    private func runKids(_ term: String) {
        let t = term.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        query = t
        searchFocused = false
        kidsSuggestions = []
        Task { await load() }
    }

    // MARK: 연관 검색어 (입력 중)

    private var kidsSuggestionsView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(kidsSuggestions, id: \.self) { s in
                Button { runKids(s) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 18, weight: .bold)).foregroundStyle(.secondary)
                        Text(s).font(.system(.title3, design: .rounded)).foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 50)
            }
        }
        .padding(.horizontal, 8)
    }

    // MARK: 최근 검색 (검색칸 비었을 때)

    private var kidsHistoryView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !library.kidsSearches.isEmpty || !library.searchHistoryEnabled {
                HStack {
                    Text("최근 검색")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Toggle(isOn: $library.searchHistoryEnabled) {
                            Label("검색 기록 저장", systemImage: "clock.arrow.circlepath")
                        }
                        if !library.kidsSearches.isEmpty {
                            Button(role: .destructive) { library.clearKidsSearches() } label: {
                                Label("검색 기록 전체 삭제", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.top, 4)
            }
            if library.kidsSearches.isEmpty {
                Text(library.searchHistoryEnabled
                     ? "검색하면 여기에 최근 검색이 쌓여요."
                     : "검색 기록 저장이 꺼져 있어요.\n위 ⚙︎ 설정에서 다시 켤 수 있어요.")
                    .font(.system(.body, design: .rounded)).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.top, 20)
            } else {
                ForEach(library.kidsSearches) { rec in
                    HStack(spacing: 12) {
                        Image(systemName: "clock")
                            .font(.system(size: 18, weight: .bold)).foregroundStyle(.secondary)
                        Button { runKids(rec.query) } label: {
                            Text(rec.query).font(.system(.title3, design: .rounded)).foregroundStyle(.primary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { library.removeKidsSearch(rec.query) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 36, height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    Divider().padding(.leading, 50)
                }
            }
        }
        .padding(.horizontal, 8)
    }

    // MARK: 카테고리 — 크고 동그란 색깔 버튼

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(categories) { c in
                    let isOn = c.id == selected && !(searching && !query.isEmpty)
                    Button {
                        query = ""
                        withAnimation(.spring) { selected = c.id }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: c.icon)
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 64, height: 64)
                                .background(c.color.gradient, in: Circle())
                                .overlay(Circle().stroke(.white, lineWidth: isOn ? 4 : 0))
                                .shadow(color: c.color.opacity(isOn ? 0.5 : 0.2), radius: isOn ? 8 : 3, y: 3)
                                .scaleEffect(isOn ? 1.08 : 1)
                            Text(c.title)
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(isOn ? c.color : .primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    // MARK: 큰 썸네일 격자

    private var grid: some View {
        Group {
            if isLoading && items.isEmpty {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 60)
            } else if failed && items.isEmpty {
                VStack(spacing: 12) {
                    Text("🙈").font(.system(size: 60))
                    Text("영상을 불러오지 못했어요").font(.system(.headline, design: .rounded))
                    Button("다시 해볼까요?") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 50)
            } else {
                LazyVGrid(columns: sizeClass == .regular
                          ? [GridItem(.adaptive(minimum: 260), spacing: 18, alignment: .top)]
                          : [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)], spacing: 18) {
                    ForEach(items) { item in
                        Button {
                            // 다음 영상도 어린이 목록 안에서만 이어지도록 목록을 재생목록으로 넘긴다
                            player.play(item, queue: items, audio: false, fromKids: true)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ThumbnailView(url: item.bestThumbnail, duration: item.duration, cornerRadius: 18)
                                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(current.color.opacity(0.35), lineWidth: 3))
                                    .shadow(color: .black.opacity(0.12), radius: 6, y: 4)
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .lineLimit(2, reservesSpace: true)
                                    .multilineTextAlignment(.leading)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .onAppear { Task { await StreamResolver.shared.prefetch([item.id]) } }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func ageColors(_ a: Age) -> [Color] {
        switch a {
        case .preschool: return [Color(red: 1.0, green: 0.55, blue: 0.70), Color(red: 0.93, green: 0.30, blue: 0.52)]
        case .younger: return [Color(red: 1.0, green: 0.72, blue: 0.30), Color(red: 0.98, green: 0.48, blue: 0.18)]
        case .tween: return [Color(red: 0.36, green: 0.66, blue: 1.0), Color(red: 0.22, green: 0.42, blue: 0.95)]
        }
    }

    private func load() async {
        isLoading = true
        failed = false
        let q = query.trimmingCharacters(in: .whitespaces)
        do {
            if searching && !q.isEmpty {
                kidsSearched = q
                library.addKidsSearch(q)
                items = try await InnerTubeClient.shared.kidsSearch(q, age: age)
            } else {
                items = try await InnerTubeClient.shared.kidsHome(params: current.params, age: age)
            }
        } catch {
            failed = true
        }
        isLoading = false
    }
}
