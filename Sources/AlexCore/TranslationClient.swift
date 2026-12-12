import Foundation

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Never forward a bearer credential to a redirected endpoint.
        completionHandler(nil)
    }
}

public struct TranslationClient: Sendable {
    public init() {}
    public func translate(text: String, context: String?, source: Language, target: Language,
                          configuration: Configuration, key: String,
                          onText: @Sendable (String) async -> Void) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.emptyInput }
        guard !key.isEmpty else { throw TranslationError.missingKey }
        guard !configuration.wireModel.isEmpty else { throw TranslationError.missingModel }
        let system = PromptTemplate.system(configuration.prompt, source: source, target: target, hasContext: context != nil)
        let body: [String: Any] = ["model": configuration.wireModel, "stream": true,
            "messages": [["role": "system", "content": system],
                         ["role": "user", "content": PromptTemplate.user(text: text, context: context)]]]
        let request = try Self.request(body, configuration: configuration, key: key, stream: true, timeout: 45)
        let (bytes, response) = try await Self.session.bytes(for: request)
        // A finish event or decoder error can precede EOF. Close only this stream.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw TranslationError.invalidStream }
        guard (200..<300).contains(http.statusCode) else { throw TranslationError.http(http.statusCode) }
        var decoder = StreamDecoder()
        var received = false
        var finished = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            switch try decoder.consume(line) {
            case .text(let text): received = true; await onText(text)
            case .finished: finished = true
            case .ignored: break
            }
            if finished { break }
        }
        try Task.checkCancellation()
        guard finished else { throw TranslationError.incompleteStream }
        guard received else { throw TranslationError.emptyResponse }
    }

    /// Looks up one hovered word. A screenshot (JPEG) goes to the hover model, which may decline with nil.
    public func lookup(word: String, context: String?, screenshot: Data?, target: Language,
                       configuration: Configuration, key: String) async throws -> WordEntry? {
        guard !key.isEmpty else { throw TranslationError.missingKey }
        let hoverModel = configuration.hoverModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = screenshot != nil && !hoverModel.isEmpty ? hoverModel : configuration.wireModel
        guard !model.isEmpty else { throw TranslationError.missingModel }
        let text = LookupPrompt.user(word: word, context: context, screenshot: screenshot != nil)
        let content: Any = screenshot.map { image in
            [["type": "text", "text": text],
             ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]]
        } ?? text
        let body: [String: Any] = ["model": model, "stream": false, "messages": [
            ["role": "system", "content": LookupPrompt.system(target: target, screenshot: screenshot != nil)],
            ["role": "user", "content": content]]]
        let request = try Self.request(body, configuration: configuration, key: key, stream: false, timeout: 30)
        let (data, response) = try await Self.session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw TranslationError.invalidStream }
        guard (200..<300).contains(http.statusCode) else { throw TranslationError.http(http.statusCode) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TranslationError.invalidStream }
        if object["error"] != nil { throw TranslationError.rejected }
        guard let choice = (object["choices"] as? [[String: Any]])?.first,
              let reply = (choice["message"] as? [String: Any])?["content"] as? String else { throw TranslationError.emptyResponse }
        if let reason = choice["finish_reason"] as? String, reason != "stop" { throw TranslationError.truncated }
        return try WordEntry.parse(reply, hasContext: context != nil)
    }

    private static func request(_ body: [String: Any], configuration: Configuration, key: String,
                                stream: Bool, timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: try configuration.completionsURL())
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // Share the transport pool only. Credentials and payloads belong to each request.
    private static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.httpShouldSetCookies = false
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.urlCache = nil
        return URLSession(configuration: options, delegate: NoRedirect(), delegateQueue: nil)
    }()
}
