import Foundation

/// YouTube 웹이 내부적으로 사용하는 InnerTube API로 검색/추천 목록을 가져온다.
/// 응답 구조가 자주 바뀌므로 JSON 전체를 재귀적으로 훑어서 영상 정보를 찾는 방식으로 파싱한다.
final class InnerTubeClient {
    static let shared = InnerTubeClient()

    private let base = "https://www.youtube.com/youtubei/v1/"
    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    private func context(music: Bool, hl: String = "ko") -> [String: Any] {
        [
            "client": [
                "clientName": music ? "WEB_REMIX" : "WEB",
                "clientVersion": music ? "1.20251110.01.00" : "2.20251110.01.00",
                "hl": hl,
                "gl": "KR",
            ],
        ]
    }

    private func post(_ endpoint: String, body: [String: Any], music: Bool = false, hl: String = "ko") async throws -> Any {
        let host = music ? "https://music.youtube.com" : "https://www.youtube.com"
        var request = URLRequest(url: URL(string: host + "/youtubei/v1/" + endpoint + "?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(host, forHTTPHeaderField: "Origin")
        request.setValue(music ? "67" : "1", forHTTPHeaderField: "X-Youtube-Client-Name")
        for (key, value) in AuthStore.shared.headers(origin: host) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        var payload = body
        payload["context"] = context(music: music, hl: hl)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppError.badResponse(status) }
        return try JSONSerialization.jsonObject(with: data)
    }

    // MARK: - Public API

    func search(_ query: String) async throws -> FeedPage {
        Self.parsePage(try await post("search", body: ["query": query]))
    }

    func searchContinuation(_ token: String) async throws -> FeedPage {
        Self.parsePage(try await post("search", body: ["continuation": token]))
    }

    /// 영상 아래 추천 목록 (첫 20개 + 다음 페이지 토큰)
    func related(videoID: String) async throws -> FeedPage {
        try await relatedWithInfo(videoID: videoID).0
    }

    /// 추천 목록 + 채널(구독)·댓글 정보를 한 번의 요청으로
    func relatedWithInfo(videoID: String) async throws -> (FeedPage, WatchInfo?) {
        let json = try await post("next", body: ["videoId": videoID])
        let secondary = Self.dig(json, "contents", "twoColumnWatchNextResults", "secondaryResults") ?? json
        var page = Self.parsePage(secondary)
        page.items = page.items.filter { $0.id != videoID }
        page.continuation = Self.lastContinuation(secondary)
        return (page, Self.parseWatchInfo(json))
    }

    // Social.swift 등 다른 파일에서 쓰는 도우미
    func postPublic(_ endpoint: String, body: [String: Any]) async throws -> Any {
        try await post(endpoint, body: body)
    }
    static func walkJSON(_ node: Any, _ visit: (String, Any) -> Void) { walk(node, visit) }
    static func digJSON(_ node: Any?, _ path: String...) -> Any? {
        var cur = node
        for key in path { cur = (cur as? [String: Any])?[key] }
        return cur
    }
    static func plainText(_ node: Any?) -> String? { text(node) }
    static func thumbnailURL(_ node: Any?) -> URL? { lastThumbnail(node) }

    func relatedContinuation(_ token: String) async throws -> FeedPage {
        let json = try await post("next", body: ["continuation": token])
        var page = Self.parsePage(json)
        page.continuation = Self.lastContinuation(json)
        return page
    }

    /// 추천 목록의 「더 보기」 토큰은 맨 마지막에 있다 (앞쪽 토큰은 상단 필터 칩용)
    static func lastContinuation(_ json: Any) -> String? {
        var token: String?
        walk(json) { key, value in
            if key == "continuationCommand", let d = value as? [String: Any], let t = d["token"] as? String { token = t }
        }
        return token
    }

    // MARK: YouTube Kids (어린이용 콘텐츠만 나오는 별도 API)

    enum KidsAge: String, CaseIterable, Identifiable {
        case preschool = "KIDS_CORPUS_PREFERENCE_PRESCHOOL"
        case younger = "KIDS_CORPUS_PREFERENCE_YOUNGER"
        case tween = "KIDS_CORPUS_PREFERENCE_TWEEN"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .preschool: return "유아 (4세 이하)"
            case .younger: return "어린이 (5~8세)"
            case .tween: return "초등 고학년 (9~12세)"
            }
        }
        /// 나이 선택 아이콘 (플랫한 SF Symbol)
        var symbol: String {
            switch self {
            case .preschool: return "teddybear.fill"
            case .younger: return "figure.child"
            case .tween: return "graduationcap.fill"
            }
        }
    }

    private func postKids(_ endpoint: String, body: [String: Any], age: KidsAge) async throws -> Any {
        let host = "https://www.youtubekids.com"
        var request = URLRequest(url: URL(string: host + "/youtubei/v1/" + endpoint + "?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(host, forHTTPHeaderField: "Origin")
        var payload = body
        payload["context"] = [
            "client": [
                "clientName": "WEB_KIDS",
                "clientVersion": "2.20251110.00.00",
                "hl": "ko",
                "gl": "KR",
                "kidsAppInfo": [
                    "contentSettings": [
                        "corpusPreference": age.rawValue,
                        "kidsNoSearchMode": "YT_KIDS_NO_SEARCH_MODE_OFF",
                    ],
                ],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppError.badResponse(status) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// params: nil=추천, "kgQCCAI="=프로그램, "kgQCCAM="=음악, "kgQCCAQ="=학습, "kgQCCAU="=탐험
    func kidsHome(params: String?, age: KidsAge) async throws -> [VideoItem] {
        var body: [String: Any] = ["browseId": "FEkids_home"]
        if let params { body["params"] = params }
        return Self.parsePage(try await postKids("browse", body: body, age: age)).items
    }

    func kidsSearch(_ query: String, age: KidsAge) async throws -> [VideoItem] {
        Self.parsePage(try await postKids("search", body: ["query": query], age: age)).items
    }

    // MARK: 로그인 계정 전용

    /// FEwhat_to_watch(맞춤 홈), FEhistory(시청 기록), FEsubscriptions(구독) 등
    func browse(_ browseID: String) async throws -> FeedPage {
        Self.parsePage(try await post("browse", body: ["browseId": browseID]))
    }

    func browseContinuation(_ token: String) async throws -> FeedPage {
        Self.parsePage(try await post("browse", body: ["continuation": token]))
    }

    struct Profile {
        var name: String? = nil
        var handle: String? = nil
        var avatar: URL? = nil
        var email: String? = nil
    }

    func accountProfile() async -> Profile? {
        let json: Any
        do {
            json = try await post("account/account_menu", body: [:])
        } catch {
            var http = "err"
            if case AppError.badResponse(let code) = error { http = String(code) }
            PlaybackDiag.report("account-menu", id: "-", details: ["http=\(http)"], includeNotes: false)
            return nil
        }
        var profile = Profile()
        var found = false
        // 응답에 어떤 계정/헤더 렌더러가 왔는지 + 그 안의 필드명을 진단용으로 수집
        var seenRenderers: [String] = []
        Self.walk(json) { key, value in
            guard let d = value as? [String: Any] else { return }
            let lk = key.lowercased()
            if key.hasSuffix("Renderer"), lk.contains("account") || lk.contains("header") || lk.contains("email") {
                if seenRenderers.count < 12 {
                    seenRenderers.append(key + "{" + d.keys.sorted().joined(separator: ",") + "}")
                }
            }
            if key == "activeAccountHeaderRenderer" {
                found = true
                if profile.name == nil { profile.name = Self.text(d["accountName"]) }
                if profile.handle == nil { profile.handle = Self.text(d["channelHandle"]) }
                if profile.avatar == nil { profile.avatar = Self.lastThumbnail(d["accountPhoto"]) }
                if profile.email == nil { profile.email = Self.text(d["email"]) }
            } else if key == "googleAccountHeaderRenderer" {
                // 채널이 없는 구글 계정 등 activeAccountHeaderRenderer가 없을 때의 대체
                found = true
                if profile.name == nil { profile.name = Self.text(d["name"]) }
                if profile.handle == nil { profile.handle = Self.text(d["channelHandle"]) }
                if profile.avatar == nil { profile.avatar = Self.lastThumbnail(d["accountPhoto"]) }
                if profile.email == nil { profile.email = Self.text(d["email"]) }
            }
        }
        // account_menu(WEB)엔 이메일이 없다 → 계정 전환 목록에서 선택된 계정의 이메일을 가져온다
        var emailDiag: [String] = []
        if profile.email == nil {
            let r = await accountEmail()
            profile.email = r.email
            emailDiag = r.diag
        }
        // 이름/핸들/이메일/아바타 중 하나라도 비어 있으면 실제 응답 구조를 1회 보고 (정상이면 조용)
        if !found || profile.name == nil || profile.handle == nil || profile.email == nil || profile.avatar == nil {
            PlaybackDiag.reportOnce("account-menu", id: "profile", details: [
                "found=\(found)",
                "name=\(profile.name != nil)", "handle=\(profile.handle != nil)",
                "email=\(profile.email != nil)", "avatar=\(profile.avatar != nil)",
            ] + seenRenderers + emailDiag)
        }
        return found ? profile : nil
    }

    /// account_menu엔 이메일이 없어서 account/accounts_list(계정 전환 목록)에서 가져온다.
    /// 필드명이 바뀌어도 되도록 "선택된 계정 항목" 안에서 이메일 형태 문자열을 찾는다.
    func accountEmail() async -> (email: String?, diag: [String]) {
        guard let json = try? await post("account/accounts_list", body: [:]) else {
            return (nil, ["accounts=fetch-fail"])
        }
        var selectedEmail: String?
        var anyEmail: String?
        var selItemKeys: [String] = []
        func scan(_ node: Any, selected: Bool) {
            if let d = node as? [String: Any] {
                let sel = selected || (d["isSelected"] as? Bool == true) || (Self.text(d["isSelected"]) == "true")
                if d["isSelected"] != nil, selItemKeys.count < 6 {
                    selItemKeys.append(d.keys.sorted().joined(separator: ","))
                }
                for (_, v) in d {
                    if let s = v as? String, Self.looksLikeEmail(s) {
                        if anyEmail == nil { anyEmail = s }
                        if sel, selectedEmail == nil { selectedEmail = s }
                    }
                    scan(v, selected: sel)
                }
            } else if let a = node as? [Any] {
                for v in a { scan(v, selected: selected) }
            }
        }
        scan(json, selected: false)
        let email = selectedEmail ?? anyEmail
        let diag = ["al-email=\(email != nil)", "al-sel=\(selectedEmail != nil)", "al-any=\(anyEmail != nil)"]
            + selItemKeys.map { "selItem{\($0)}" }
        return (email, diag)
    }

    /// 이메일 형태인지 간단 판정 (공백 없음 + @ 뒤에 점 있는 도메인)
    static func looksLikeEmail(_ s: String) -> Bool {
        guard s.count >= 5, s.count <= 254, !s.contains(" "), !s.contains("\n") else { return false }
        guard let at = s.firstIndex(of: "@"), at != s.startIndex else { return false }
        let domain = s[s.index(after: at)...]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".") && !domain.contains("@")
    }

    /// 로그인한 계정의 YouTube 시청 기록에 남긴다 (yt-dlp --mark-watched 와 같은 방식)
    func markWatched(videoID: String) async {
        guard AuthStore.shared.isLoggedIn,
              let json = try? await post("player", body: ["videoId": videoID]),
              let base = Self.dig(json, "playbackTracking", "videostatsPlaybackUrl", "baseUrl") as? String,
              var comps = URLComponents(string: base)
        else { return }

        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let cpn = String((0..<16).map { _ in alphabet.randomElement()! })
        var items = comps.queryItems ?? []
        items.removeAll { $0.name == "ver" || $0.name == "cpn" }
        items.append(URLQueryItem(name: "ver", value: "2"))
        items.append(URLQueryItem(name: "cpn", value: cpn))
        comps.queryItems = items
        guard let url = comps.url else { return }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in AuthStore.shared.headers(origin: "https://www.youtube.com") {
            request.setValue(value, forHTTPHeaderField: key)
        }
        _ = try? await session.data(for: request)
    }

    /// 쇼츠 목록: 검색 결과 안의 쇼츠 선반 + 3분 이하 세로 영상
    func shorts(_ query: String, continuation: String? = nil) async throws -> FeedPage {
        var body: [String: Any] = ["query": query]
        if let continuation { body = ["continuation": continuation] }
        return Self.parseShortsPage(try await post("search", body: body))
    }

    /// YouTube Music 검색의 「노래」 필터 — 영상이 아니라 음반사가 등록한 음원만 나온다
    private static let songFilter = "EgWKAQIIAWoMEA4QChADEAQQCRAF"

    /// 음원만 검색 (YouTube Music 「노래」 탭)
    func searchSongs(_ query: String) async -> [VideoItem] {
        guard let json = try? await post("search", body: ["query": query, "params": Self.songFilter], music: true)
        else { return [] }
        return Self.parseMusicPage(json, songsOnly: true)
    }

    /// 음악 탭의 추천 목록 (차트·장르·분위기). YouTube Music 재생목록을 열어 그 안의 음원만 모은다.
    /// 뮤직비디오·일반 영상은 넣지 않는다.
    func musicSongs(_ query: String) async -> [VideoItem] {
        var songs: [VideoItem] = []
        var known = Set<String>()
        func add(_ items: [VideoItem]) { songs += items.filter { known.insert($0.id).inserted } }

        let page = try? await post("search", body: ["query": query], music: true)
        // 재생목록에 뮤직비디오만 들어 있는 경우도 있어서, 음원이 충분히 모일 때까지 몇 개 더 연다
        for id in (page.map { Self.playlistIDs(in: $0) } ?? []).prefix(5) {
            guard let json = try? await post("browse", body: ["browseId": id], music: true) else { continue }
            add(Self.parseMusicPage(json, songsOnly: true))
            if songs.count >= 12 { return Array(songs.prefix(60)) }
        }
        if let page { add(Self.parseMusicPage(page, songsOnly: true)) }
        if songs.count < 8 { add(await searchSongs(query)) }
        return Array(songs.prefix(60))
    }

    /// 사용자가 직접 입력한 음악 검색. songs = 음원, videos = 음원이 없을 때만 채우는 관련 영상
    /// ('궁디팡팡'처럼 음원은 반주(Inst)뿐이고 보컬 원곡은 영상으로만 있는 곡을 놓치지 않기 위함)
    func searchMusic(_ query: String) async -> (songs: [VideoItem], videos: [VideoItem]) {
        let ranked = Self.rankMusic(query, await searchSongs(query))
        let matched = ranked.filter { Self.matchesQuery(query, $0) }
        // 맞는 곡이 있으면 그 곡들만. 없으면('뉴진스' ↔ 'NewJeans'처럼 표기가 다른 경우) 검색 순위를 믿는다
        let songs = matched.isEmpty ? ranked : matched
        if songs.contains(where: { !Self.isInstrumental($0.title) }) { return (songs, []) }

        var known = Set(songs.map(\.id))
        let found = ((try? await search(query))?.items ?? []).filter { item in
            guard Self.matchesQuery(query, item), let s = Self.seconds(of: item.duration),
                  (30...3600).contains(s) else { return false }
            return known.insert(item.id).inserted
        }
        return (songs, Self.rankMusic(query, found))
    }

    /// 반주/노래방 버전인가 (제목에 Inst/MR/Karaoke/반주 등). 보컬 원곡과 구분해 뒤로 보낼 때 쓴다.
    static func isInstrumental(_ title: String) -> Bool {
        let s = title.lowercased()
        return s.contains("inst") || s.contains("instrumental") || s.contains("karaoke")
            || s.contains("(mr)") || s.contains(" mr)") || s.contains("backing")
            || title.contains("반주") || title.contains("노래방")
    }

    /// 사용자가 직접 입력한 음악 검색 결과를 관련성 순으로 정렬한다 (안정 정렬).
    /// ① 검색어 제목과 맞는 곡 먼저, 그중 ② 보컬 원곡이 반주(Inst)보다 앞. ③ 그 외는 원래 순서 유지.
    static func rankMusic(_ query: String, _ songs: [VideoItem]) -> [VideoItem] {
        let matchVocal = songs.filter { matchesQuery(query, $0) && !isInstrumental($0.title) }
        let matchInst  = songs.filter { matchesQuery(query, $0) &&  isInstrumental($0.title) }
        let rest       = songs.filter { !matchesQuery(query, $0) }
        return matchVocal + matchInst + rest
    }

    /// 검색어와 항목(제목·아티스트)의 관련성. 공백·기호를 지운 정규화 문자열 부분일치 또는
    /// 2글자 이상 토큰의 60% 이상 포함이면 관련 있다고 본다. (한글 음절은 alphanumerics에 포함됨)
    static func matchesQuery(_ query: String, _ item: VideoItem) -> Bool {
        func norm(_ s: String) -> String {
            String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
        }
        let q = norm(query)
        guard !q.isEmpty else { return true }
        let hay = norm(item.title + " " + item.channel)
        if hay.contains(q) { return true }
        let tokens = query.lowercased().split(separator: " ").map { norm(String($0)) }.filter { $0.count >= 2 }
        guard tokens.count >= 2 else { return false }
        let hit = tokens.filter { hay.contains($0) }.count
        return Double(hit) / Double(tokens.count) >= 0.6
    }

    /// YouTube Music 가사 (가사가 등록된 노래만). 본문과 출처(예: "출처: LyricFind")
    /// 가사. YouTube Music 가사가 한국 노래인데 로마자(영어 발음 표기)로만 오는 경우가 있어서,
    /// 한글이 하나도 없으면 LRCLIB(무료 가사 DB)에서 한글 원문을 찾아 대신 보여준다.
    func lyrics(videoID: String, title: String = "", artist: String = "", seconds: Double? = nil) async -> (text: String, source: String?)? {
        let yt = await lyrics(videoID: videoID, hl: "ko")
        if let yt, Self.hangulCount(yt.text) > 0 { return yt }
        if let original = await Self.lrclib(title: title, artist: artist, seconds: seconds,
                                            requireHangul: yt != nil) {
            return original
        }
        return yt
    }

    static func hangulCount(_ s: String) -> Int {
        s.unicodeScalars.filter { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }.count
    }

    /// "아이유 (IU) - Topic", "[MV] 밤편지 (Official)" 같은 표기를 검색어로 정리
    static func cleanLyricsQuery(_ s: String) -> String {
        var t = s.replacingOccurrences(of: " - Topic", with: "")
        t = t.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)|【[^】]*】"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\b(official|music video|m/?v|lyrics?|audio|video)\b"#, with: " ", options: .regularExpression)
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func lrclib(title: String, artist: String, seconds: Double?, requireHangul: Bool) async -> (text: String, source: String?)? {
        var parts = title.components(separatedBy: " - ")
        var track = cleanLyricsQuery(parts.count > 1 ? parts.removeLast() : title)
        var singer = cleanLyricsQuery(parts.count >= 1 && title.contains(" - ") ? parts.joined(separator: " - ") : artist)
        if track.isEmpty { track = cleanLyricsQuery(title) }
        if singer.isEmpty { singer = cleanLyricsQuery(artist) }
        guard !track.isEmpty else { return nil }
        var queries: [[URLQueryItem]] = [[URLQueryItem(name: "track_name", value: track), URLQueryItem(name: "artist_name", value: singer)]]
        queries.append([URLQueryItem(name: "q", value: "\(singer) \(track)")])
        queries.append([URLQueryItem(name: "q", value: track)])
        for items in queries {
            var comps = URLComponents(string: "https://lrclib.net/api/search")!
            comps.queryItems = items
            var req = URLRequest(url: comps.url!)
            req.setValue("KTUBE/1.0", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 10
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            let picked = list.compactMap { r -> (String, Double)? in
                guard let text = r["plainLyrics"] as? String, !text.isEmpty else { return nil }
                if requireHangul && hangulCount(text) == 0 { return nil }
                let diff = seconds.map { abs(((r["duration"] as? Double) ?? 0) - $0) } ?? 0
                if let seconds, seconds > 0, diff > 15 { return nil }
                return (text, diff)
            }.min { $0.1 < $1.1 }
            if let picked { return (picked.0, "출처: LRCLIB") }
        }
        return nil
    }

    private func lyrics(videoID: String, hl: String) async -> (text: String, source: String?)? {
        guard let next = try? await post("next", body: ["videoId": videoID], music: true, hl: hl) else { return nil }
        var browseID: String?
        Self.walk(next) { key, value in
            if browseID == nil, key == "browseId", let id = value as? String, id.hasPrefix("MPLY") { browseID = id }
        }
        guard let browseID, let json = try? await post("browse", body: ["browseId": browseID], music: true, hl: hl) else { return nil }
        var text: String?
        var source: String?
        Self.walk(json) { key, value in
            guard key == "musicDescriptionShelfRenderer", let d = value as? [String: Any] else { return }
            text = Self.runsText(d["description"])
            source = Self.runsText(d["footer"])
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (text, source)
    }

    private static func runsText(_ node: Any?) -> String? {
        if let runs = dig(node, "runs") as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined()
        }
        return text(node)
    }

    /// YouTube Music 「라디오」 — 이 노래와 비슷한 곡들 (YouTube Music 추천 알고리즘)
    func musicRadio(seed videoID: String) async -> [VideoItem] {
        guard let json = try? await post("next", body: ["videoId": videoID, "playlistId": "RDAMVM" + videoID], music: true)
        else { return [] }
        return Self.parseRadio(json).filter { $0.id != videoID }
    }

    static func parseRadio(_ json: Any) -> [VideoItem] {
        var items: [VideoItem] = []
        var seen = Set<String>()
        func add(_ d: [String: Any]) {
            guard isSong(d), let id = d["videoId"] as? String, seen.insert(id).inserted else { return }
            let title = text(d["title"]) ?? ""
            let byline = (dig(d, "longBylineText", "runs") as? [[String: Any]])?.first?["text"] as? String
                ?? (dig(d, "shortBylineText", "runs") as? [[String: Any]])?.first?["text"] as? String ?? ""
            let thumb = lastThumbnail(d["thumbnail"])
            items.append(VideoItem(id: id, title: title, channel: byline, channelThumbnail: nil,
                                   thumbnail: upscaleMusicThumbnail(thumb), duration: text(d["lengthText"]),
                                   views: nil, published: nil, isLive: false))
        }
        // 뮤직비디오에는 같은 곡의 음원이 짝(counterpart)으로 딸려 온다 → 둘 다 훑어 음원만 담는다
        walk(json) { key, value in
            if key == "playlistPanelVideoRenderer", let d = value as? [String: Any] { add(d) }
        }
        return items
    }

    /// 검색 결과 안의 재생목록 ID ("VL..." browseId), 나온 순서대로
    static func playlistIDs(in json: Any) -> [String] {
        var ids: [String] = []
        walk(json) { key, value in
            if key == "browseId", let id = value as? String, id.hasPrefix("VL"), !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    func suggestions(for query: String) async -> [String] {
        guard !query.isEmpty,
              var comps = URLComponents(string: "https://suggestqueries.google.com/complete/search")
        else { return [] }
        comps.queryItems = [
            .init(name: "client", value: "firefox"),
            .init(name: "ds", value: "yt"),
            .init(name: "hl", value: "ko"),
            .init(name: "q", value: query),
        ]
        guard let url = comps.url,
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count > 1,
              let list = json[1] as? [String]
        else { return [] }
        return list
    }

    // MARK: - Parsing

    static func parsePage(_ json: Any) -> FeedPage {
        var items: [VideoItem] = []
        var seen = Set<String>()
        var token: String?

        walk(json) { key, value in
            guard let dict = value as? [String: Any] else { return }
            var parsed: VideoItem?
            switch key {
            case "videoRenderer", "compactVideoRenderer", "gridVideoRenderer", "playlistVideoRenderer":
                parsed = parseVideoRenderer(dict)
            case "lockupViewModel":
                parsed = parseLockup(dict)
            case "continuationCommand":
                if token == nil { token = dict["token"] as? String }
            default:
                break
            }
            if let parsed, !Blocklist.shared.isBlocked(parsed), !NotInterested.shared.isHidden(parsed), seen.insert(parsed.id).inserted {
                items.append(parsed)
            }
        }
        return FeedPage(items: items, continuation: token)
    }

    static func parseShortsPage(_ json: Any) -> FeedPage {
        var items: [VideoItem] = []
        var seen = Set<String>()
        var token: String?

        walk(json) { key, value in
            guard let dict = value as? [String: Any] else { return }
            var parsed: VideoItem?
            switch key {
            case "shortsLockupViewModel":
                parsed = parseShortsLockup(dict)
            case "reelItemRenderer":
                if let id = dict["videoId"] as? String {
                    parsed = VideoItem(id: id, title: text(dict["headline"]) ?? "", channel: "",
                                       channelThumbnail: nil, thumbnail: lastThumbnail(dict["thumbnail"]),
                                       duration: nil, views: text(dict["viewCountText"]), published: nil, isLive: false)
                }
            case "videoRenderer":
                if let video = parseVideoRenderer(dict), let seconds = seconds(of: video.duration), seconds <= 180 {
                    parsed = video
                }
            case "continuationCommand":
                if token == nil { token = dict["token"] as? String }
            default:
                break
            }
            if let parsed, !Blocklist.shared.isBlocked(parsed), !NotInterested.shared.isHidden(parsed), seen.insert(parsed.id).inserted {
                items.append(parsed)
            }
        }
        return FeedPage(items: items, continuation: token)
    }

    /// YouTube Music 항목이 음원(앨범 트랙)인가. 뮤직비디오·일반 영상이면 false.
    /// 종류 표시가 없으면 표지로 판단한다 (영상은 i.ytimg.com 화면 캡처, 음원은 앨범 표지)
    private static func isSong(_ d: [String: Any]) -> Bool {
        func kind(_ endpoint: Any?) -> String? {
            dig(endpoint, "watchEndpoint", "watchEndpointMusicSupportedConfigs",
                "watchEndpointMusicConfig", "musicVideoType") as? String
        }
        let titleRun = ((d["flexColumns"] as? [[String: Any]])?.first)
            .flatMap { dig($0, "musicResponsiveListItemFlexColumnRenderer", "text", "runs") as? [[String: Any]] }?.first
        let found = kind(d["navigationEndpoint"])
            ?? kind(dig(d, "overlay", "musicItemThumbnailOverlayRenderer", "content",
                        "musicPlayButtonRenderer", "playNavigationEndpoint"))
            ?? kind(titleRun?["navigationEndpoint"])
        if let found { return found == "MUSIC_VIDEO_TYPE_ATV" }
        let thumb = lastThumbnail(dig(d, "thumbnail", "musicThumbnailRenderer", "thumbnail")) ?? lastThumbnail(d["thumbnail"])
        return !(thumb?.host ?? "").hasSuffix("ytimg.com")
    }

    static func parseMusicPage(_ json: Any, songsOnly: Bool = false) -> [VideoItem] {
        var items: [VideoItem] = []
        var seen = Set<String>()
        walk(json) { key, value in
            guard key == "musicResponsiveListItemRenderer", let d = value as? [String: Any] else { return }
            // 노래/동영상만 (재생목록·앨범·아티스트·에피소드는 videoId가 없거나 타입으로 걸러냄).
            // 음악 비디오(동영상 선반·최상위 결과)는 playlistItemData 없이 watchEndpoint에만 videoId가 있다
            // → 그 경우도 꺼내야 보컬 원곡(예: '궁디팡팡')이 반주(Inst)에 밀리지 않고 나온다.
            guard let id = (dig(d, "playlistItemData", "videoId") as? String) ?? firstWatchVideoID(d) else { return }
            if songsOnly, !isSong(d) { return }

            let columns = d["flexColumns"] as? [[String: Any]] ?? []
            func column(_ i: Int) -> [String] {
                guard columns.count > i,
                      let runs = dig(columns[i], "musicResponsiveListItemFlexColumnRenderer", "text", "runs") as? [[String: Any]]
                else { return [] }
                return runs.compactMap { $0["text"] as? String }
                    .filter { $0.trimmingCharacters(in: .whitespaces) != "•" && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            }
            let title = column(0).joined()
            var meta = column(1)
            let typeLabels: Set<String> = ["노래", "Song", "동영상", "Video"]
            let excluded: Set<String> = ["에피소드", "Episode", "팟캐스트", "Podcast", "재생목록", "Playlist"]
            if let first = meta.first, excluded.contains(first) { return }
            if let first = meta.first, typeLabels.contains(first) { meta.removeFirst() }
            guard seen.insert(id).inserted else { return }
            // 재생목록 안의 노래는 재생 시간이 오른쪽 고정 칸(fixedColumns)에 있다
            let fixed = (d["fixedColumns"] as? [[String: Any]])?.first
                .flatMap { text(dig($0, "musicResponsiveListItemFixedColumnRenderer", "text")) }
            let duration = meta.last.flatMap { seconds(of: $0) != nil ? $0 : nil } ?? fixed.flatMap { seconds(of: $0) != nil ? $0 : nil }
            let artist = meta.first { seconds(of: $0) == nil } ?? ""
            let thumb = lastThumbnail(dig(d, "thumbnail", "musicThumbnailRenderer", "thumbnail"))

            items.append(VideoItem(id: id, title: title, channel: artist, channelThumbnail: nil,
                                   thumbnail: upscaleMusicThumbnail(thumb), duration: duration,
                                   views: nil, published: nil, isLive: false))
        }
        return items
    }

    /// "3:45", "1:02:03" → 초. 형식이 아니면 nil
    static func seconds(of text: String?) -> Int? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0
        for part in parts {
            guard let n = Int(part) else { return nil }
            total = total * 60 + n
        }
        return total
    }

    private static func upscaleMusicThumbnail(_ url: URL?) -> URL? {
        guard let url else { return nil }
        let s = url.absoluteString
        if let range = s.range(of: #"=w\d+-h\d+"#, options: .regularExpression) {
            return URL(string: s.replacingCharacters(in: range, with: "=w400-h400"))
        }
        return url
    }

    private static func parseShortsLockup(_ d: [String: Any]) -> VideoItem? {
        var id = dig(d, "onTap", "innertubeCommand", "reelWatchEndpoint", "videoId") as? String
        if id == nil, let entity = d["entityId"] as? String {
            id = entity.replacingOccurrences(of: "shorts-shelf-item-", with: "")
        }
        guard let id, !id.isEmpty else { return nil }
        return VideoItem(
            id: id,
            title: dig(d, "overlayMetadata", "primaryText", "content") as? String ?? "",
            channel: "",
            channelThumbnail: nil,
            thumbnail: lastSource(dig(d, "thumbnail", "sources")),
            duration: nil,
            views: dig(d, "overlayMetadata", "secondaryText", "content") as? String,
            published: nil,
            isLive: false
        )
    }

    /// 행(row) 안에서 재생용 videoId를 찾는다 (watchEndpoint.videoId). 음악 비디오·최상위 결과용.
    /// 재생목록·앨범·아티스트 행은 watchEndpoint가 없어(browseEndpoint) nil → 그대로 걸러진다.
    static func firstWatchVideoID(_ node: Any) -> String? {
        var found: String?
        walk(node) { key, value in
            guard found == nil, key == "watchEndpoint", let d = value as? [String: Any],
                  let id = d["videoId"] as? String, !id.isEmpty else { return }
            found = id
        }
        return found
    }

    private static func walk(_ node: Any, _ visit: (String, Any) -> Void) {
        if let dict = node as? [String: Any] {
            for (key, value) in dict {
                visit(key, value)
                walk(value, visit)
            }
        } else if let array = node as? [Any] {
            for value in array { walk(value, visit) }
        }
    }

    private static func dig(_ node: Any?, _ path: String...) -> Any? {
        var current = node
        for key in path {
            guard let dict = current as? [String: Any] else { return nil }
            current = dict[key]
        }
        return current
    }

    private static func text(_ node: Any?) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let s = dict["simpleText"] as? String { return s }
        if let runs = dict["runs"] as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined()
        }
        if let s = dict["content"] as? String { return s }
        return nil
    }

    private static func makeURL(_ string: String?) -> URL? {
        guard let string else { return nil }
        return URL(string: string.hasPrefix("//") ? "https:" + string : string)
    }

    private static func lastThumbnail(_ node: Any?) -> URL? {
        guard let list = dig(node, "thumbnails") as? [[String: Any]] else { return nil }
        return makeURL(list.last?["url"] as? String)
    }

    private static func lastSource(_ node: Any?) -> URL? {
        guard let list = node as? [[String: Any]] else { return nil }
        return makeURL(list.last?["url"] as? String)
    }

    /// 세로(쇼츠형) 영상인가 — 가장 큰 썸네일의 세로가 가로보다 크면 세로. 홈 와이드 목록에서 걸러
    /// Shorts 선반과 구분하는 데 쓴다. (videoRenderer.thumbnail.thumbnails)
    private static func isVerticalThumb(_ node: Any?) -> Bool? {
        guard let list = dig(node, "thumbnails") as? [[String: Any]],
              let best = list.max(by: { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }),
              let w = best["width"] as? Int, let h = best["height"] as? Int, w > 0, h > 0 else { return nil }
        return h > w
    }

    /// 세로 판정 (lockupViewModel 등의 sources: [{url,width,height}])
    private static func isVerticalSource(_ node: Any?) -> Bool? {
        guard let list = node as? [[String: Any]],
              let best = list.max(by: { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }),
              let w = best["width"] as? Int, let h = best["height"] as? Int, w > 0, h > 0 else { return nil }
        return h > w
    }

    /// 쇼츠인가 — 검색/피드의 videoRenderer에서 쇼츠는 ① 썸네일 오버레이 style이 "SHORTS"이거나
    /// ② 네비게이션이 /shorts/ 로 간다. 세로 영상이라도 썸네일이 16:9로 합성돼 비율 판정이 빗나가므로
    /// (예: '화제의 영상' 세로 클립) 이 신호로 잡아야 홈 와이드 목록에서 확실히 뺄 수 있다.
    private static func isShortRenderer(_ d: [String: Any]) -> Bool {
        var short = false
        walk(d["thumbnailOverlays"] as Any) { key, value in
            if !short, key == "thumbnailOverlayTimeStatusRenderer",
               let o = value as? [String: Any], (o["style"] as? String) == "SHORTS" { short = true }
        }
        if short { return true }
        if let url = dig(d, "navigationEndpoint", "commandMetadata", "webCommandMetadata", "url") as? String,
           url.hasPrefix("/shorts/") { return true }
        return dig(d, "navigationEndpoint", "reelWatchEndpoint") != nil
    }

    /// 홈에 너무 자주 끼는 "실시간 인기차트·플레이리스트·노래모음" 류. 홈 '전체'에서만 뺀다(검색엔 그대로).
    /// 1시간+ 는 사실상 모음/연속재생, 또는 차트·모음 제목 + 10분 이상.
    static func isChartCompilation(_ item: VideoItem) -> Bool {
        let s = seconds(of: item.duration)
        if let s, s >= 3600 { return true }
        let t = item.title.lowercased()
        let keys = ["플레이리스트", "playlist", "인기차트", "실시간 인기", "top100", "top 100",
                    "노래모음", "연속듣기", "연속재생", "연속 재생", "가요모음", "히트곡 모음", "모음집"]
        let farm = keys.contains { t.contains($0) }
        return farm && (s ?? 0) >= 600
    }

    private static func contains(_ node: Any?, _ needle: String) -> Bool {
        guard let node else { return false }
        if let s = node as? String { return s.contains(needle) }
        var found = false
        walk(node) { _, value in
            if !found, let s = value as? String, s.contains(needle) { found = true }
        }
        return found
    }

    /// 영상 정보 안에서 채널 ID(UC…)를 찾는다 (채널 이름·사진의 링크)
    private static func channelID(in node: Any?) -> String? {
        guard let node else { return nil }
        var found: String?
        walk(node) { key, value in
            if found == nil, key == "browseId", let id = value as? String, id.hasPrefix("UC") { found = id }
        }
        return found
    }

    private static func parseVideoRenderer(_ d: [String: Any]) -> VideoItem? {
        guard let id = d["videoId"] as? String else { return nil }
        let channelThumb = lastThumbnail(dig(d, "channelThumbnailSupportedRenderers", "channelThumbnailWithLinkRenderer", "thumbnail"))
            ?? lastThumbnail(d["channelThumbnail"])
        let isLive = contains(d["badges"], "LIVE_NOW") || contains(d["thumbnailOverlays"], "LIVE")
        return VideoItem(
            id: id,
            title: text(d["title"]) ?? "",
            channel: text(d["ownerText"]) ?? text(d["longBylineText"]) ?? text(d["shortBylineText"]) ?? "",
            channelThumbnail: channelThumb,
            thumbnail: lastThumbnail(d["thumbnail"]),
            duration: text(d["lengthText"]),
            views: text(d["shortViewCountText"]) ?? text(d["viewCountText"]),
            published: text(d["publishedTimeText"]),
            isLive: isLive && d["lengthText"] == nil,
            channelID: channelID(in: d["ownerText"]) ?? channelID(in: d["longBylineText"])
                ?? channelID(in: d["shortBylineText"]) ?? channelID(in: d["channelThumbnailSupportedRenderers"]),
            // 쇼츠 신호(오버레이·/shorts/)를 우선, 없으면 썸네일 세로>가로. 홈에서 쇼츠를 Shorts 선반과 구분
            isVertical: (isShortRenderer(d) || isVerticalThumb(d["thumbnail"]) == true) ? true : nil
        )
    }

    private static func parseLockup(_ d: [String: Any]) -> VideoItem? {
        guard (d["contentType"] as? String) == "LOCKUP_CONTENT_TYPE_VIDEO",
              let id = d["contentId"] as? String
        else { return nil }

        let meta = dig(d, "metadata", "lockupMetadataViewModel")
        let title = dig(meta, "title", "content") as? String ?? ""
        let rows = dig(meta, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []
        let parts: [[String]] = rows.map { row in
            (row["metadataParts"] as? [[String: Any]] ?? []).compactMap { dig($0, "text", "content") as? String }
        }

        var duration: String?
        if let image = dig(d, "contentImage") {
            walk(image) { key, value in
                if duration == nil, key == "thumbnailBadgeViewModel", let s = dig(value, "text") as? String {
                    duration = s
                }
            }
        }

        let secondRow = parts.count > 1 ? parts[1] : []
        return VideoItem(
            id: id,
            title: title,
            channel: parts.first?.first ?? "",
            channelThumbnail: lastSource(dig(meta, "image", "decoratedAvatarViewModel", "avatar", "avatarViewModel", "image", "sources")),
            thumbnail: lastSource(dig(d, "contentImage", "thumbnailViewModel", "image", "sources")),
            duration: duration,
            views: secondRow.first,
            published: secondRow.count > 1 ? secondRow[1] : nil,
            isLive: (duration ?? "").contains("실시간") || (duration ?? "").uppercased().contains("LIVE"),
            channelID: channelID(in: meta),
            isVertical: isVerticalSource(dig(d, "contentImage", "thumbnailViewModel", "image", "sources"))
        )
    }
}
