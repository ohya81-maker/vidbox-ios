import Foundation
import SwiftUI

// MARK: - 채널 차단
//
// 차단한 채널의 영상은 홈·검색·쇼츠·다음 영상 어디에도 나오지 않고 재생되지 않는다.
// 영상 ⋮ 메뉴에서 차단(채널 ID + 이름) 또는 보관함에서 이름(일부)으로 차단.
// 안드로이드 앱과 같은 규칙: ID가 같거나, 이름이 같거나, (이름 규칙이면) 이름에 그 글자가 들어가면 차단.

struct BlockRule: Codable, Identifiable, Hashable {
    var id: String { (channelID ?? "") + "|" + name + (keyword ? "|k" : "") }
    var channelID: String?
    var name: String
    /// true면 이름에 이 글자가 들어간 채널 모두
    var keyword: Bool
    var avatar: URL?
    var addedAt: Date = Date()
}

final class Blocklist: ObservableObject, @unchecked Sendable {
    static let shared = Blocklist()
    private let key = "blocklist.v1"
    private let lock = NSLock()
    private var _rules: [BlockRule] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([BlockRule].self, from: data) {
            _rules = list
        } else {
            // 처음 실행: 기본 차단 (안드로이드와 같음)
            _rules = [BlockRule(channelID: nil, name: "전광훈", keyword: true),
                      BlockRule(channelID: nil, name: "전한길", keyword: true)]
            save()
        }
    }

    var rules: [BlockRule] {
        lock.lock(); defer { lock.unlock() }
        return _rules
    }

    func isBlocked(channelID: String?, name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        lock.lock(); defer { lock.unlock() }
        for r in _rules {
            if let id = r.channelID, let c = channelID, !id.isEmpty, id == c { return true }
            if !n.isEmpty, !r.name.isEmpty {
                if r.keyword ? n.localizedCaseInsensitiveContains(r.name) : n == r.name { return true }
            }
        }
        return false
    }

    func isBlocked(_ item: VideoItem) -> Bool {
        if JellyfinCatalog.isJellyfin(item.id) { return false }
        return isBlocked(channelID: item.channelID, name: item.channel)
    }

    func filter(_ items: [VideoItem]) -> [VideoItem] { items.filter { !isBlocked($0) } }

    func block(channelID: String?, name: String, avatar: URL? = nil) {
        let rule = BlockRule(channelID: channelID, name: name, keyword: false, avatar: avatar)
        mutate { list in
            if !list.contains(where: { ($0.channelID != nil && $0.channelID == channelID) || (!$0.keyword && $0.name == name) }) {
                list.insert(rule, at: 0)
            }
        }
    }

    func blockKeyword(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        mutate { list in
            if !list.contains(where: { $0.keyword && $0.name == t }) {
                list.insert(BlockRule(channelID: nil, name: t, keyword: true), at: 0)
            }
        }
    }

    func unblock(_ rule: BlockRule) {
        mutate { list in list.removeAll { $0.id == rule.id } }
    }

    private func mutate(_ change: (inout [BlockRule]) -> Void) {
        lock.lock()
        change(&_rules)
        lock.unlock()
        save()
        DispatchQueue.main.async { self.objectWillChange.send() }
    }

    private func save() {
        lock.lock()
        let data = try? JSONEncoder().encode(_rules)
        lock.unlock()
        if let data { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - 관심 없음 (약한 신호)
//
// '채널 차단'이 영상을 완전히 없애는 것과 달리, '관심 없음'은 YouTube처럼
// ① 누른 그 영상 하나를 숨기고 ② 해당 채널의 노출을 점점 줄인다.
// 같은 채널을 여러 번 누를수록 적게 나오고(1회=절반 이하, 2회=아주 드물게), 3회 이상이면 사실상 안 나온다.
// 완전 차단이 아니므로 보관함 > '관심 없음 기록'에서 한 번에 초기화할 수 있다.
final class NotInterested: ObservableObject, @unchecked Sendable {
    static let shared = NotInterested()
    private let hiddenKey = "notInterested.hidden.v1"    // 숨긴 영상 ID
    private let channelsKey = "notInterested.channels.v1" // 채널키 → 횟수(점수)
    private let lock = NSLock()
    private var _hidden: Set<String> = []
    private var _channels: [String: Int] = [:]

    init() {
        if let a = UserDefaults.standard.array(forKey: hiddenKey) as? [String] { _hidden = Set(a) }
        if let d = UserDefaults.standard.dictionary(forKey: channelsKey) as? [String: Int] { _channels = d }
    }

    private func channelKey(channelID: String?, name: String) -> String {
        if let id = channelID, !id.isEmpty { return "id:" + id }
        return "name:" + name.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 완전히 가려야 하는가 — 이 영상을 숨겼거나, 채널을 3회 이상 '관심 없음' 했을 때.
    func isHidden(_ item: VideoItem) -> Bool {
        if JellyfinCatalog.isJellyfin(item.id) { return false }
        lock.lock(); defer { lock.unlock() }
        if _hidden.contains(item.id) { return true }
        return (_channels[channelKey(channelID: item.channelID, name: item.channel)] ?? 0) >= 3
    }

    /// 목록에서 숨긴 영상은 빼고, 관심 낮은 채널은 솎아 내 노출을 줄인다(완전 제거 아님).
    func filter(_ items: [VideoItem]) -> [VideoItem] {
        lock.lock()
        let hidden = _hidden, channels = _channels
        lock.unlock()
        guard !hidden.isEmpty || !channels.isEmpty else { return items }
        var seen: [String: Int] = [:]   // 채널별로 지금까지 몇 번째인지
        var kept: [String: Int] = [:]   // 채널별로 몇 개 남겼는지
        var out: [VideoItem] = []
        out.reserveCapacity(items.count)
        for item in items {
            if JellyfinCatalog.isJellyfin(item.id) { out.append(item); continue }
            if hidden.contains(item.id) { continue }
            let k = channelKey(channelID: item.channelID, name: item.channel)
            let score = channels[k] ?? 0
            if score <= 0 { out.append(item); continue }
            if score >= 3 { continue }            // 사실상 숨김
            let stride = score + 1                 // 1회→2개당 1개, 2회→3개당 1개
            let cap = 3 - score                    // 1회→최대 2개, 2회→최대 1개
            let idx = seen[k, default: 0]; seen[k] = idx + 1
            if idx % stride == 0, kept[k, default: 0] < cap {
                kept[k] = (kept[k] ?? 0) + 1
                out.append(item)
            }
        }
        return out
    }

    /// 영상 ⋮ 메뉴에서 '관심 없음'을 눌렀을 때: 그 영상 숨김 + 채널 점수 +1.
    func mark(_ item: VideoItem) {
        guard !JellyfinCatalog.isJellyfin(item.id) else { return }
        lock.lock()
        _hidden.insert(item.id)
        if _hidden.count > 3000 { _hidden = Set(_hidden.suffix(2000)) }
        if !item.channel.isEmpty || item.channelID != nil {
            let k = channelKey(channelID: item.channelID, name: item.channel)
            _channels[k] = (_channels[k] ?? 0) + 1
        }
        lock.unlock()
        save()
        DispatchQueue.main.async { self.objectWillChange.send() }
    }

    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return _hidden.isEmpty && _channels.isEmpty }

    func reset() {
        lock.lock(); _hidden.removeAll(); _channels.removeAll(); lock.unlock()
        save()
        DispatchQueue.main.async { self.objectWillChange.send() }
    }

    private func save() {
        lock.lock()
        let h = Array(_hidden), c = _channels
        lock.unlock()
        UserDefaults.standard.set(h, forKey: hiddenKey)
        UserDefaults.standard.set(c, forKey: channelsKey)
    }
}

// MARK: - 홈 '전체' 순환 (매번 다른 영상이 위로)
//
// 앱을 껐다 켜거나 다음 날 다시 들어가도 늘 같은 영상이 상단에 보이던 문제를 고친다.
// ① 최근 홈 상단에 보여 준 영상 ID를 기억해 두었다가 다음에 아래로 내리고,
// ② 열 때마다 인기/이슈 주제를 순환해서 맞춤 추천에 섞는다 (YouTube의 인기·이슈 반영).
enum HomeRotation {
    private static let topKey = "home.recentTop.v1"
    private static let idxKey = "home.topicIndex.v1"

    /// 최근 홈 상단에 보여 준 영상들 (다음 번엔 아래로 내린다)
    static var recentTop: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: topKey) ?? [])
    }

    /// 이번에 상단에 보여 준 영상들을 기록 (최근 120개 유지)
    static func record(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var list = ids + (UserDefaults.standard.stringArray(forKey: topKey) ?? []).filter { !ids.contains($0) }
        if list.count > 120 { list = Array(list.prefix(120)) }
        UserDefaults.standard.set(list, forKey: topKey)
    }

    /// 인기/이슈 주제 풀. 열 때마다 이어지는 자리에서 꺼내 순환한다 (앱을 껐다 켜도 다음 주제로)
    private static let pool = [
        "인기 급상승", "요즘 화제 영상", "실시간 인기", "오늘 이슈 영상",
        "지금 뜨는 영상", "최신 인기 동영상", "화제의 영상", "인기 급상승 동영상",
    ]

    /// 이번에 쓸 인기/이슈 주제 n개 (순환). 다음 호출은 그다음 자리에서 시작.
    static func trendingTopics(_ n: Int = 2) -> [String] {
        let count = min(n, pool.count)
        var idx = UserDefaults.standard.integer(forKey: idxKey)
        var out: [String] = []
        for _ in 0..<count { out.append(pool[idx % pool.count]); idx += 1 }
        UserDefaults.standard.set(idx % pool.count, forKey: idxKey)
        return out
    }
}

// MARK: - 보관함의 「차단한 채널」 (댓글 창처럼 아래에서 올라와 바로 보인다)

struct BlockedChannelsSheet: View {
    @ObservedObject private var blocklist = Blocklist.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemove: BlockRule?
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                if blocklist.rules.isEmpty {
                    Text("차단한 채널이 없어요").font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(blocklist.rules) { rule in
                    HStack(spacing: 12) {
                        avatar(rule)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(rule.keyword ? "이름에 '\(rule.name)'이(가) 들어간 채널 모두" : "채널 차단")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button { pendingRemove = rule } label: {
                            Text("해제")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.plain)
            .navigationTitle("차단한 채널 \(blocklist.rules.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showAdd = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("채널 이름으로 차단 추가")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("닫기")
                }
            }
            .alert("차단을 해제할까요?", isPresented: Binding(
                get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }
            ), presenting: pendingRemove) { rule in
                Button("'\(rule.name)' 차단 해제", role: .destructive) {
                    withAnimation { blocklist.unblock(rule) }
                }
                Button("취소", role: .cancel) {}
            } message: { rule in
                Text(rule.keyword ? "이름에 '\(rule.name)'이(가) 들어간 채널의 영상이 다시 보이게 돼요."
                                  : "'\(rule.name)' 채널의 영상이 다시 보이게 돼요.")
            }
            .sheet(isPresented: $showAdd) { AddBlockSheet() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func avatar(_ rule: BlockRule) -> some View {
        if let url = rule.avatar {
            AvatarView(url: url, size: 36)
        } else {
            Text(String(rule.name.prefix(1)))
                .font(.subheadline.weight(.bold))
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
    }
}


// MARK: - 차단 추가: 채널을 검색해서 고르기 (오타 없이). 고르지 않고 입력한 글자로 막는 것도 그대로 가능

struct AddBlockSheet: View {
    @ObservedObject private var blocklist = Blocklist.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [ChannelHit] = []
    @State private var searching = false
    @State private var searchedFor = ""
    @FocusState private var focused: Bool

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("채널 이름 검색 (예: 한길뉴스)", text: $query)
                            .focused($focused)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !trimmed.isEmpty {
                    Section {
                        if searching && hits.isEmpty {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        } else if hits.isEmpty && searchedFor == trimmed {
                            Text("찾은 채널이 없어요").font(.subheadline).foregroundStyle(.secondary)
                        }
                        ForEach(hits) { h in hitRow(h) }
                    } header: {
                        Text("검색 결과에서 고르면 그 채널만 정확히 막아요")
                    }

                    Section {
                        let already = blocklist.rules.contains { $0.keyword && $0.name == trimmed }
                        Button {
                            withAnimation { blocklist.blockKeyword(trimmed) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "textformat").frame(width: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("'\(trimmed)' 글자로 막기").font(.subheadline.weight(.semibold))
                                    Text("이름에 이 글자가 들어간 채널 모두 (실제 채널 이름이 다르면 안 막혀요)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                capsule(already ? "추가됨" : "차단", on: already)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(already)
                    } header: {
                        Text("검색 결과 없이 입력한 글자 그대로")
                    }
                }
            }
            .navigationTitle("채널 차단 추가")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("닫기")
                }
            }
            .task(id: trimmed) { await search(trimmed) }
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
    }

    private func hitRow(_ h: ChannelHit) -> some View {
        let blocked = blocklist.isBlocked(channelID: h.id, name: h.name)
        return HStack(spacing: 12) {
            AvatarView(url: h.avatar, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(h.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text([h.handle, h.subscribers].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                withAnimation { blocklist.block(channelID: h.id, name: h.name, avatar: h.avatar) }
            } label: {
                capsule(blocked ? "차단됨" : "차단", on: blocked)
            }
            .buttonStyle(.plain)
            .disabled(blocked)
        }
    }

    private func capsule(_ text: String, on: Bool) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .foregroundStyle(on ? Color.secondary : Color(.systemBackground))
            .background(on ? Color.primary.opacity(0.08) : Color.primary, in: Capsule())
    }

    private func search(_ q: String) async {
        guard !q.isEmpty else { hits = []; searchedFor = ""; return }
        // 입력이 멈추면 찾는다
        try? await Task.sleep(nanoseconds: 400_000_000)
        if Task.isCancelled { return }
        searching = true
        defer { searching = false }
        let found = (try? await InnerTubeClient.shared.searchChannels(q)) ?? []
        if Task.isCancelled { return }
        hits = found
        searchedFor = q
    }
}
