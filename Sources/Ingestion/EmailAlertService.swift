import Foundation
/// Phase 4 extension point. Mail access requires user consent and is intentionally opt-in.
actor EmailAlertService { func poll() async throws -> [Transaction] { [] } }
