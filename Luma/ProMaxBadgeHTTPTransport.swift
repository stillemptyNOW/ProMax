import Foundation

/// This value must be provided by a reviewed deployment configuration, never a
/// server response, invite, MAX profile, user-entered URL or UI setting. There
/// is deliberately no built-in origin/audience or production instantiation.
struct ProMaxBadgeHTTPSOrigin: Hashable {
    let host: String
    let port: Int
    init?(host:String,port:Int = 443) {
        let value = host.lowercased()
        guard host == value, (1...253).contains(value.utf8.count), (1...65535).contains(port),
              value.contains("."), value.split(separator:".",omittingEmptySubsequences:false).allSatisfy({ label in
                  !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" &&
                  label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }), !value.hasSuffix(".invalid"), !value.hasSuffix(".local") else { return nil }
        self.host = value; self.port = port
    }
    func url(_ route: ProMaxBadgeRoute) -> URL? {
        var c = URLComponents();c.scheme="https";c.host=host;c.port=port == 443 ? nil : port;c.path=route.rawValue
        return c.url
    }
    func matches(_ url: URL?) -> Bool {
        guard let url,let c = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return false }
        return c.scheme == "https" && c.host == host && (c.port ?? 443) == port && c.user == nil && c.password == nil && c.query == nil && c.fragment == nil
    }
}

#if canImport(Darwin)
private final class ProMaxBadgeRejectRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    // Never use HTTP basic/digest, proxy credentials or client certificates.
    // Ordinary TLS server trust remains entirely under system validation.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

/// Default system TLS verification, exact independently approved origin and
/// origin-specific audience, no cookies/cache/redirect or alternate auth.
/// Synthetic local-v1 is never usable through this network transport.
@MainActor final class ProMaxBadgeHTTPTransport: ProMaxBadgeTransport {
    let audience: String
    private let origin: ProMaxBadgeHTTPSOrigin
    private let session: URLSession
    init?(origin: ProMaxBadgeHTTPSOrigin, independentlyApprovedOrigins: [ProMaxBadgeHTTPSOrigin:String]) {
        guard let approvedAudience = independentlyApprovedOrigins[origin], ProMaxBadgeContract.validAudience(approvedAudience),
              approvedAudience != ProMaxBadgeContract.audience else { return nil }
        self.origin=origin; self.audience=approvedAudience
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache=nil; configuration.httpCookieStorage=nil; configuration.httpShouldSetCookies=false
        configuration.urlCredentialStorage=nil; configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest=10;configuration.timeoutIntervalForResource=15
        session=URLSession(configuration:configuration,delegate:ProMaxBadgeRejectRedirect(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }
    func post(_ route: ProMaxBadgeRoute, body: Data, bearer: String?) async throws -> ProMaxBadgeWireResponse {
        let limit=route.rawValue.hasPrefix("/v1/auth/") ? 1024 : 256
        guard let url=origin.url(route),origin.matches(url),body.count <= limit, !body.isEmpty,
              bearer.map(ProMaxBadgeWire.bearer) ?? true else { throw ProMaxBadgeClientError.malformed }
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:10)
        request.httpMethod="POST";request.httpBody=body
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue(String(body.count),forHTTPHeaderField:"Content-Length")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        if let bearer { request.setValue("Bearer \(bearer)",forHTTPHeaderField:"Authorization") }
        let (bytes,response) = try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse,origin.matches(http.url),http.url == url,
              (200...599).contains(http.statusCode), !(300...399).contains(http.statusCode),
              http.expectedContentLength <= Int64(limit),
              http.value(forHTTPHeaderField:"Content-Type") == "application/json",
              http.value(forHTTPHeaderField:"Cache-Control")?.lowercased().split(separator:",").contains(where:{ $0.trimmingCharacters(in:.whitespaces) == "no-store" }) == true else { throw ProMaxBadgeClientError.malformed }
        var data=Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw ProMaxBadgeClientError.malformed }
            data.append(byte)
        }
        return .init(status:http.statusCode,body:data)
    }
}
#endif
