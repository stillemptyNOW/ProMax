import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keep the known WEB handshake shape without reading hardware, OS release
/// or local time zone. Stable installation ID remains necessary for resume.
enum MaxConnectionPrivacy {
    static let agent = "ProMax/0.1.0"
    static func profile(_ model:LoginDevice) -> Fields {
        let custom = model.valid
        return ["deviceType":"WEB","pushDeviceType":"WEBPUSH",
                "locale":"ru","deviceLocale":"ru","osVersion":custom ? model.os : "iOS",
                "deviceName":custom ? model.name : "ProMax iPhone",
                "headerUserAgent":agent,"isPwa":false,"appVersion":"26.9.6",
                "screen":custom ? model.screen : "844x390 3.0x","timezone":"UTC"]
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }
}

final class MaxNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
