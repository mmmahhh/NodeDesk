import Foundation

/// 热门榜单、抽奖福利：都是拿普通列表页拼出来的（站点没有专门的接口）
extension SiteClient {
    static let hotTTL: TimeInterval = 120
    /// 每次并发 2 页，两批之间停一下，减少触发限流
    static let hotBatchGap: Duration = .milliseconds(180)

    private struct PageRequest {
        let category: String
        let sort: FeedSort
        let page: Int
        var query: String? = nil
    }

    /// 热门：按时间范围采样若干页，合并打分。结果缓存 2 分钟
    func hot(range: HotRange, force: Bool = false) async throws -> FeedPage {
        try await cache.value("hot:\(range.rawValue)", ttl: Self.hotTTL, force: force) { [self] in
            var jobs = range.samplePages.reply.map { PageRequest(category: "all", sort: .reply, page: $0) }
                + range.samplePages.post.map { PageRequest(category: "all", sort: .postTime, page: $0) }
            if range.includesAward { jobs.append(PageRequest(category: "award", sort: .reply, page: 1)) }

            var pages: [[FeedItem]] = []
            var firstError: Error?
            var stopError: SiteError?
            var stopped = false
            for start in stride(from: 0, to: jobs.count, by: 2) where !stopped {
                if start > 0 { try await Task.sleep(for: Self.hotBatchGap) }
                let first = jobs[start]
                let second = start + 1 < jobs.count ? jobs[start + 1] : nil
                async let a = fetch(first, force: force)
                async let b = second == nil ? nil : fetch(second!, force: force)
                for result in [await a, await b].compactMap({ $0 }) {
                    switch result {
                    case .success(let page):
                        pages.append(page.items)
                    case .failure(let error):
                        let e = SiteError.from(error)
                        if e == .cancelled { throw e }
                        firstError = firstError ?? e
                        // 被限流、站点过载或要验证：这一批处理完就不再发后面的请求，用已经拿到的
                        if Self.stopsSampling(e) {
                            stopped = true
                            stopError = stopError ?? e
                        }
                    }
                }
            }
            // 一页都没拿到：优先报导致停止的原因（限流 / 验证 / 503）
            guard !pages.isEmpty else { throw stopError ?? firstError ?? SiteError.structureChanged }
            return FeedPage(items: HotScore.rank(pages, range: range, now: Date()), currentPage: 1, maxPage: 1, config: nil)
        }
    }

    /// 读请求遇 429 时 SiteBridge 已经重试过一次，到这里还是限流就说明真被限了。
    /// 站点的 503 是 nginx 的 HTML 页，没有 JSON 消息，会保持 http(503)
    static func stopsSampling(_ e: SiteError) -> Bool {
        switch e {
        case .rateLimited, .challenge, .http(503): true
        default: false
        }
    }

    /// 抽奖：搜"抽奖"第 page 页；第 1 页再合并全站第 1 页。只要有一边成功就有结果
    func lottery(sort: FeedSort, page: Int, force: Bool = false) async throws -> FeedPage {
        async let search = fetch(PageRequest(category: "all", sort: sort, page: page, query: "抽奖"), force: force)
        async let home = page == 1 ? fetch(PageRequest(category: "all", sort: sort, page: 1), force: force) : nil
        let results = [await search, await home]
        for case .failure(let error)? in results where SiteError.from(error) == .cancelled { throw SiteError.cancelled }

        let searchPage = try? results[0]?.get()
        let homePage = try? results[1]?.get()
        guard searchPage != nil || homePage != nil else {
            if case .failure(let error)? = results[0] { throw error }
            throw SiteError.structureChanged
        }
        let items = Lottery.merge([searchPage?.items ?? [], homePage?.items ?? []], sort: sort)
        // 搜索失败只剩全站页：不翻页（全站的页数和搜索无关），刷新即重试
        return FeedPage(items: items, currentPage: page, maxPage: searchPage?.maxPage ?? 1, config: nil)
    }

    private func fetch(_ r: PageRequest, force: Bool) async -> Result<FeedPage, Error> {
        do {
            return .success(try await feed(category: r.category, sort: r.sort, page: r.page, query: r.query, force: force))
        } catch {
            return .failure(error)
        }
    }
}
