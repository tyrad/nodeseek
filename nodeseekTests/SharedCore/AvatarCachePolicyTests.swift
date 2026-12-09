//
//  AvatarCachePolicyTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct AvatarCachePolicyTests {
    @Test func fixedExpirationsAreBoundedAndMemoryDoesNotExceedDisk() {
        #expect(AvatarCachePolicy.diskExpirationSeconds == 24 * 60 * 60)
        #expect(AvatarCachePolicy.memoryExpirationSeconds == 4 * 60 * 60)
        #expect(AvatarCachePolicy.memoryExpirationSeconds < AvatarCachePolicy.diskExpirationSeconds)
        #expect(AvatarCachePolicy.diskSizeLimitBytes == 50 * 1024 * 1024)
    }

    @Test func needsCacheResetWhenStoredVersionIsMissingOrOlder() {
        #expect(AvatarCachePolicy.needsCacheReset(storedVersion: nil))
        #expect(AvatarCachePolicy.needsCacheReset(storedVersion: 0))
        #expect(AvatarCachePolicy.needsCacheReset(storedVersion: AvatarCachePolicy.policyVersion - 1))
        #expect(AvatarCachePolicy.needsCacheReset(storedVersion: AvatarCachePolicy.policyVersion) == false)
        #expect(AvatarCachePolicy.needsCacheReset(storedVersion: AvatarCachePolicy.policyVersion + 1) == false)
    }

    @Test func storageRuleSummaryReflectsCapacityAndFixedTTL() {
        #expect(AvatarCachePolicy.storageRuleSummary == "超过 50 MB 或缓存满 24 小时后自动清理")
    }
}
