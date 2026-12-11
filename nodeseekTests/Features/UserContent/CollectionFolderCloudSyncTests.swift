import Foundation
import Testing
@testable import nodeseek

@MainActor
struct CollectionFolderCloudSyncTests {
    private func makeProfileData(entitlements: [String: Any]) throws -> Data {
        let plist: [String: Any] = ["Name": "Test Profile", "Entitlements": entitlements]
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        // 模拟真实 .mobileprovision 前后带 CMS 二进制封装的结构。
        var blob = Data([0x30, 0x82, 0x01, 0x02, 0x06, 0x09])
        blob.append(xml)
        blob.append(Data([0x31, 0x00, 0xAA, 0xBB]))
        return blob
    }

    @Test func assessSigningCoversOfficialAndSideloadCases() throws {
        let unsigned = CollectionFolderCloudSync.assessSigning(
            signingAllowed: false,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: nil,
            isAppGroupAvailable: true
        )
        #expect(unsigned.status == .unsignedBuild)
        #expect(!unsigned.isAllowed)

        let sideloaded = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek.D273FT4X74",
            embeddedProfileData: nil,
            isAppGroupAvailable: false
        )
        #expect(sideloaded.status == .bundleIDMismatch)
        #expect(!sideloaded.isAllowed)

        let noCloudKitProfile = try makeProfileData(entitlements: [
            "application-identifier": "Z9K94479DQ.com.mistj.nodeseek"
        ])
        let missingService = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: noCloudKitProfile,
            isAppGroupAvailable: true
        )
        #expect(missingService.status == .missingCloudKitService)
        #expect(!missingService.isAllowed)

        let wrongContainerProfile = try makeProfileData(entitlements: [
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.other.app"],
            "com.apple.developer.icloud-container-environment": ["Production"]
        ])
        let missingContainer = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: wrongContainerProfile,
            isAppGroupAvailable: true
        )
        #expect(missingContainer.status == .missingContainerID)
        #expect(!missingContainer.isAllowed)

        let noEnvProfile = try makeProfileData(entitlements: [
            "com.apple.developer.icloud-services": "*",
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.mistj.nodeseek"]
        ])
        let missingEnv = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: noEnvProfile,
            isAppGroupAvailable: true
        )
        #expect(missingEnv.status == .missingCloudEnvironment)
        #expect(!missingEnv.isAllowed)

        let strippedFakeSign = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: nil,
            isAppGroupAvailable: false
        )
        #expect(strippedFakeSign.status == .appGroupUnavailable)
        #expect(!strippedFakeSign.isAllowed)

        let officialTestFlightProfile = try makeProfileData(entitlements: [
            "com.apple.developer.icloud-services": "*",
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.mistj.nodeseek"],
            "com.apple.developer.icloud-container-environment": ["Production", "Development"]
        ])
        let tfReady = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: officialTestFlightProfile,
            isAppGroupAvailable: true
        )
        #expect(tfReady.status == .profileReady)
        #expect(tfReady.isAllowed)
        #expect(tfReady.hasEmbeddedProfile)
        #expect(tfReady.environmentValues == ["Production", "Development"])

        let appStoreReady = CollectionFolderCloudSync.assessSigning(
            signingAllowed: true,
            bundleIdentifier: "com.mistj.nodeseek",
            embeddedProfileData: nil,
            isAppGroupAvailable: true
        )
        #expect(appStoreReady.status == .appStoreReady)
        #expect(appStoreReady.isAllowed)
        #expect(!appStoreReady.hasEmbeddedProfile)
    }

    @Test func newInstallDefaultsToDisabledEvenWhenCloudSigned() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try #require(UserDefaults(suiteName: "cloud-sync-\(UUID().uuidString)"))
        var recorded: [(Bool, CollectionFolderCloudSync.SigningAssessment)] = []
        let ready = CollectionFolderCloudSync.SigningAssessment(
            status: .appStoreReady,
            hasEmbeddedProfile: false,
            environmentValues: []
        )
        let sync = CollectionFolderCloudSync(
            store: CollectionFolderStore(directory: directory),
            userDefaults: defaults,
            signingAssessmentProvider: { ready },
            diagnosticsRecorder: { recorded.append(($0, $1)) }
        )

        #expect(sync.isCloudSupported)
        #expect(!sync.enabled)
        sync.start()
        #expect(recorded.last?.0 == false)
        #expect(recorded.last?.1 == ready)
    }

    @Test func previouslySyncedUserRetainsEnabledWhenCloudSigned() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CollectionFolderStore(directory: directory)
        try store.transaction { $0.bindCloud(owner: "_existing_owner") }
        let defaults = try #require(UserDefaults(suiteName: "cloud-sync-\(UUID().uuidString)"))
        let ready = CollectionFolderCloudSync.SigningAssessment(
            status: .profileReady,
            hasEmbeddedProfile: true,
            environmentValues: ["Production"]
        )
        let sync = CollectionFolderCloudSync(
            store: store,
            userDefaults: defaults,
            signingAssessmentProvider: { ready },
            diagnosticsRecorder: { _, _ in }
        )

        #expect(sync.enabled)
        #expect(defaults.object(forKey: "CollectionFolders.iCloudEnabled") as? Bool == true)
    }

    @Test func sideloadedBuildRefusesEnableAndShowsUnavailableStatus() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CollectionFolderStore(directory: directory)
        try store.transaction { $0.bindCloud(owner: "_existing_owner") }
        let defaults = try #require(UserDefaults(suiteName: "cloud-sync-\(UUID().uuidString)"))
        var recorded: [(Bool, CollectionFolderCloudSync.SigningAssessment)] = []
        let mismatch = CollectionFolderCloudSync.SigningAssessment(
            status: .bundleIDMismatch,
            hasEmbeddedProfile: true,
            environmentValues: []
        )
        let sync = CollectionFolderCloudSync(
            store: store,
            userDefaults: defaults,
            signingAssessmentProvider: { mismatch },
            diagnosticsRecorder: { recorded.append(($0, $1)) }
        )

        #expect(!sync.isCloudSupported)
        #expect(!sync.enabled)
        sync.start()
        #expect(sync.status == UserContentL10n.text("此构建未启用 iCloud"))
        sync.setEnabled(true)
        #expect(!sync.enabled)
        #expect(sync.status == UserContentL10n.text("此构建未启用 iCloud"))
        #expect(recorded.last?.0 == false)
        #expect(recorded.last?.1 == mismatch)
    }

    @Test func signingAssessmentIsCachedAcrossRepeatedReads() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try #require(UserDefaults(suiteName: "cloud-sync-cache-\(UUID().uuidString)"))
        var assessmentCalls = 0
        let mismatch = CollectionFolderCloudSync.SigningAssessment(
            status: .bundleIDMismatch,
            hasEmbeddedProfile: true,
            environmentValues: []
        )
        let sync = CollectionFolderCloudSync(
            store: CollectionFolderStore(directory: directory),
            userDefaults: defaults,
            signingAssessmentProvider: {
                assessmentCalls += 1
                return mismatch
            },
            diagnosticsRecorder: { _, _ in }
        )

        #expect(!sync.isCloudSupported)
        #expect(!sync.enabled)
        sync.start()
        sync.setEnabled(true)
        #expect(!sync.enabled)
        #expect(assessmentCalls == 1)
    }
}
