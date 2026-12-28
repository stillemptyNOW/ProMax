import Foundation
import XCTest
@testable import ProMax

final class NativeIncomingAdmissionTests: XCTestCase {
    @MainActor private final class FakeProvider: NativeIncomingProvider {
        let result: NativeIncomingProviderPolicy?
        private(set) var requests = [MaxCallInbox.Connection]()
        init(_ result: NativeIncomingProviderPolicy?) { self.result = result }
        func policy(for scope: MaxCallInbox.Connection) -> NativeIncomingProviderPolicy? {
            requests.append(scope)
            return result
        }
    }
    @MainActor func testMissingProviderAndUnauthenticatedScopeFailClosed() throws {
        let scope = try XCTUnwrap(MaxCallInbox.Connection(account: 1, generation: 1))
        let provider = FakeProvider(nil)
        XCTAssertNil(NativeIncomingAdmission.policy(provider: nil, scope: scope))
        XCTAssertNil(NativeIncomingAdmission.policy(provider: provider, scope: nil))
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertNil(NativeIncomingAdmission.policy(provider: provider, scope: scope))
        XCTAssertEqual(provider.requests, [scope])
    }

    @MainActor func testProviderMustMatchAccountAndGenerationAndOrigins() throws {
        let scope = try XCTUnwrap(MaxCallInbox.Connection(account: 1, generation: 2))
        let previous = try XCTUnwrap(MaxCallInbox.Connection(account: 1, generation: 1))
        let other = try XCTUnwrap(MaxCallInbox.Connection(account: 2, generation: 2))
        let profile = NativeVoiceClientInfo(capabilities: "fixture", device: "fixture",
            platform: "fixture", clientType: "fixture", appVersion: "fixture", osVersion: "fixture")
        func policy(_ binding: MaxCallInbox.Connection, _ origins: Set<NativeVoiceTLSOrigin>) -> NativeIncomingProviderPolicy {
            .init(scope: binding, profile: profile, origins: origins, relayOnly: true)
        }
        let origins: Set<NativeVoiceTLSOrigin> = [.init(host: "example.invalid")]
        for candidate in [policy(previous, origins), policy(other, origins), policy(scope, [])] {
            XCTAssertNil(NativeIncomingAdmission.policy(provider: FakeProvider(candidate), scope: scope))
        }
        XCTAssertEqual(NativeIncomingAdmission.policy(provider: FakeProvider(policy(scope, origins)), scope: scope)?.scope, scope)
    }
}
