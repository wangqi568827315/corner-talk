import Foundation

struct WebSearchClient: Sendable {
    let session: URLSession

    init(session: URLSession? = nil) {
        if let session { self.session = session } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 25
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        }
    }

    static func endpoint(for provider: WebSearchProviderKind, customBaseURL: String) throws -> URL {
        let raw = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = raw.isEmpty ? provider.defaultBaseURL : raw
        guard var components = URLComponents(string: target),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              scheme == "https" || (scheme == "http" && ChatClient.isLocalHost(host)),
              components.user == nil, components.password == nil,
              components.fragment == nil else {
            throw ChatError.invalidURL
        }
        if provider == .searxng {
            let trimmedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if trimmedPath.isEmpty {
                components.path = "/search"
            } else if !trimmedPath.hasSuffix("search") {
                components.path = "/" + trimmedPath + "/search"
            }
        }
        guard let url = components.url else { throw ChatError.invalidURL }
        return url
    }

    static func isLocalEndpoint(for settings: WebSearchSettings) -> Bool {
        ChatClient.isLocalEndpoint(settings.effectiveBaseURL)
    }

    static func buildRequest(settings: WebSearchSettings, query: String, key: String?) throws -> URLRequest {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { throw ChatError.searchFailed("搜索关键词不能为空。") }
        let baseURL = try endpoint(for: settings.provider, customBaseURL: settings.customBaseURL)
        let limit = settings.clampedMaxResults
        let trimmedKey = key?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch settings.provider {
        case .tavily:
            guard let trimmedKey, !trimmedKey.isEmpty else { throw ChatError.searchAuthFailed }
            struct Body: Encodable {
                let api_key: String
                let query: String
                let max_results: Int
                let search_depth = "basic"
                let include_answer = false
            }
            var request = URLRequest(url: baseURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONEncoder().encode(Body(api_key: trimmedKey, query: cleanQuery, max_results: limit))
            return request

        case .bocha:
            guard let trimmedKey, !trimmedKey.isEmpty else { throw ChatError.searchAuthFailed }
            struct Body: Encodable {
                let query: String
                let count: Int
                let summary = true
            }
            var request = URLRequest(url: baseURL)
            request.httpMethod = "POST"
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONEncoder().encode(Body(query: cleanQuery, count: limit))
            return request

        case .brave:
            guard let trimmedKey, !trimmedKey.isEmpty else { throw ChatError.searchAuthFailed }
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                throw ChatError.invalidURL
            }
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "q", value: cleanQuery))
            items.append(URLQueryItem(name: "count", value: "\(limit)"))
            components.queryItems = items
            guard let url = components.url else { throw ChatError.invalidURL }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(trimmedKey, forHTTPHeaderField: "X-Subscription-Token")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request

        case .serper:
            guard let trimmedKey, !trimmedKey.isEmpty else { throw ChatError.searchAuthFailed }
            struct Body: Encodable {
                let q: String
                let num: Int
            }
            var request = URLRequest(url: baseURL)
            request.httpMethod = "POST"
            request.setValue(trimmedKey, forHTTPHeaderField: "X-API-KEY")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONEncoder().encode(Body(q: cleanQuery, num: limit))
            return request

        case .searxng:
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                throw ChatError.invalidURL
            }
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "q", value: cleanQuery))
            items.append(URLQueryItem(name: "format", value: "json"))
            components.queryItems = items
            guard let url = components.url else { throw ChatError.invalidURL }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let trimmedKey, !trimmedKey.isEmpty {
                request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            }
            return request
        }
    }

    static func parseResults(data: Data, provider: WebSearchProviderKind,
                             query: String, limit: Int) throws -> [WebSearchSource] {
        let rawItems: [(title: String, url: String, snippet: String)]
        switch provider {
        case .tavily:
            struct Response: Decodable {
                struct Item: Decodable {
                    var title: String?
                    var url: String?
                    var content: String?
                }
                var results: [Item]?
            }
            let decoded = try decode(Response.self, from: data)
            rawItems = (decoded.results ?? []).compactMap { item in
                guard let url = item.url else { return nil }
                return (item.title ?? url, url, item.content ?? "")
            }

        case .bocha:
            struct Response: Decodable {
                struct Payload: Decodable {
                    struct WebPages: Decodable {
                        struct Item: Decodable {
                            var name: String?
                            var url: String?
                            var summary: String?
                            var snippet: String?
                        }
                        var value: [Item]?
                    }
                    var webPages: WebPages?
                }
                var data: Payload?
            }
            let decoded = try decode(Response.self, from: data)
            rawItems = (decoded.data?.webPages?.value ?? []).compactMap { item in
                guard let url = item.url else { return nil }
                let body = (item.summary?.isEmpty == false ? item.summary : item.snippet) ?? ""
                return (item.name ?? url, url, body)
            }

        case .brave:
            struct Response: Decodable {
                struct Web: Decodable {
                    struct Item: Decodable {
                        var title: String?
                        var url: String?
                        var description: String?
                    }
                    var results: [Item]?
                }
                var web: Web?
            }
            let decoded = try decode(Response.self, from: data)
            rawItems = (decoded.web?.results ?? []).compactMap { item in
                guard let url = item.url else { return nil }
                return (item.title ?? url, url, item.description ?? "")
            }

        case .serper:
            struct Response: Decodable {
                struct Item: Decodable {
                    var title: String?
                    var link: String?
                    var snippet: String?
                }
                var organic: [Item]?
            }
            let decoded = try decode(Response.self, from: data)
            rawItems = (decoded.organic ?? []).compactMap { item in
                guard let url = item.link else { return nil }
                return (item.title ?? url, url, item.snippet ?? "")
            }

        case .searxng:
            struct Response: Decodable {
                struct Item: Decodable {
                    var title: String?
                    var url: String?
                    var content: String?
                }
                var results: [Item]?
            }
            let decoded = try decode(Response.self, from: data)
            rawItems = (decoded.results ?? []).compactMap { item in
                guard let url = item.url else { return nil }
                return (item.title ?? url, url, item.content ?? "")
            }
        }

        var seen = Set<String>()
        var results: [WebSearchSource] = []
        for item in rawItems {
            let cleanURL = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsedURL = URL(string: cleanURL),
                  let scheme = parsedURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  seen.insert(cleanURL).inserted else { continue }
            let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanSnippet = item.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
            results.append(WebSearchSource(
                title: cleanTitle.isEmpty ? cleanURL : cleanTitle,
                url: cleanURL,
                snippet: cleanSnippet,
                query: query
            ))
            if results.count >= max(1, limit) { break }
        }
        return results
    }

    static func parseToolQuery(from arguments: String, fallback: String = "") -> String {
        if let data = arguments.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["query", "q", "keywords", "search_query"] {
                if let value = object[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
        }
        return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validateStatus(_ code: Int) throws {
        switch code {
        case 200..<300: break
        case 401, 403: throw ChatError.searchAuthFailed
        case 429: throw ChatError.searchRateLimited
        default: throw ChatError.searchFailed("搜索引擎返回 HTTP \(code)。")
        }
    }

    func search(query: String, settings: WebSearchSettings, key: String?) async throws -> [WebSearchSource] {
        let request = try Self.buildRequest(settings: settings, query: query, key: key)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ChatError.searchFailed("收到无效的搜索引擎响应。")
        }
        try Self.validateStatus(http.statusCode)
        return try Self.parseResults(data: data, provider: settings.provider,
                                     query: query, limit: settings.clampedMaxResults)
    }

    func testConnection(settings: WebSearchSettings, key: String?) async throws -> (latencyMS: Int, count: Int) {
        let start = Date()
        let results = try await search(query: "Swift programming language", settings: settings, key: key)
        let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
        return (ms, results.count)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ChatError.searchFailed("无法解析搜索结果 JSON。") }
    }
}
