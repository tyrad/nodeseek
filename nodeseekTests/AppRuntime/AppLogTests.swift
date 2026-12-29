//
//  AppLogTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/2.
//

import Foundation
import Testing
import UIKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct AppLogTests {
    @Test func fileLoggingDefaultsToDisabled() async throws {
        await FileLoggingTestGate.shared.withExclusiveAccess {
            let previousFileLoggingEnabled = NodeSeekDebugConfig.enableFileLogging
            let previousAvatarLoggingEnabled = NodeSeekDebugConfig.enableAvatarImageLogs
            defer {
                NodeSeekDebugConfig.enableFileLogging = previousFileLoggingEnabled
                NodeSeekDebugConfig.enableAvatarImageLogs = previousAvatarLoggingEnabled
            }

            NodeSeekDebugConfig.resetRuntimeLoggingForTesting()

            #expect(NodeSeekDebugConfig.enableFileLogging == false)
        }
    }

    @Test func fileLoggingWritesOnlyWhenDebugSwitchIsEnabled() async throws {
        try await withTemporaryFileLogging { directory in
            NodeSeekDebugConfig.enableFileLogging = false
            AppLog.info(.service, "disabled message")
            AppLog.flushFileLogsForTesting()
            #expect(FileManager.default.fileExists(atPath: logURL(in: directory).path) == false)

            NodeSeekDebugConfig.enableFileLogging = true
            AppLog.warning(.webView, "enabled message")
            AppLog.flushFileLogsForTesting()

            let content = try String(contentsOf: logURL(in: directory), encoding: .utf8)
            #expect(content.contains("[warning] [WebView] ["))
            #expect(content.contains("enabled message"))
            #expect(content.contains("disabled message") == false)
        }
    }

    @Test func oversizedLogKeepsOnlyNewestWholeLines() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nodeseek.log")
        let lines = (0 ..< 200).map { "第\($0)行 日志内容\n" }.joined()
        try Data(lines.utf8).write(to: url)

        try AppLogFileWriter.keepNewestBytes(500, of: url)

        let content = try String(contentsOf: url, encoding: .utf8)
        #expect(content.utf8.count <= 500)
        #expect(content.hasPrefix("第"))
        #expect(content.hasSuffix("第199行 日志内容\n"))
    }

    @Test func fileLoggingSwitchPersistsPreferenceToUserDefaults() async throws {
        await FileLoggingTestGate.shared.withExclusiveAccess {
            let defaults = UserDefaults.standard
            let storageKey = NodeSeekDebugConfig.fileLoggingStorageKeyForTesting
            let previousValue = defaults.object(forKey: storageKey)
            let previousFileLoggingEnabled = NodeSeekDebugConfig.enableFileLogging
            defer {
                if let previousValue {
                    defaults.set(previousValue, forKey: storageKey)
                } else {
                    defaults.removeObject(forKey: storageKey)
                }
                NodeSeekDebugConfig.enableFileLogging = previousFileLoggingEnabled
            }

            defaults.removeObject(forKey: storageKey)
            NodeSeekDebugConfig.resetRuntimeLoggingForTesting()
            NodeSeekDebugConfig.enableFileLogging = true

            #expect(defaults.bool(forKey: storageKey) == true)
        }
    }

    @Test func readsCurrentFileLogContent() async throws {
        try await withTemporaryFileLogging { _ in
            AppLog.info(.postDetail, "detail log message")
            AppLog.flushFileLogsForTesting()

            let content = try AppLog.fileLogContent()

            #expect(AppLog.fileLogURL.lastPathComponent == "nodeseek.log")
            #expect(content.contains("[info] [PostDetail] ["))
            #expect(content.contains("detail log message"))
        }
    }

    @Test func previewReadsOnlyRecentUTF8BytesAndKeepsFullLog() async throws {
        try await withTemporaryFileLogging { directory in
            let url = logURL(in: directory)
            #expect(try AppLog.fileLogPreview().text.isEmpty)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let small = "一条日志\n"
            try Data(small.utf8).write(to: url)
            let shortPreview = try AppLog.fileLogPreview()
            #expect(shortPreview.text == small)
            #expect(!shortPreview.truncated)

            let large = "最早记录\n" + String(repeating: "新", count: 100_000) + "\n"
            try Data(large.utf8).write(to: url)
            let preview = try AppLog.fileLogPreview()
            #expect(preview.truncated)
            #expect(large.hasSuffix(preview.text))
            #expect((32_766...32_768).contains(preview.text.utf8.count))
            #expect(try AppLog.fileLogContent() == large)
        }
    }

    @Test func widgetRecordsAppearInPreviewAndCopyAndAreDeletedWithAppLogs() async throws {
        try await withTemporaryFileLogging { directory in
            let widget = ProbeWidgetLog()
            defer { widget.clear() }
            widget.append("failure=unreachable cache=stale age_s=1800")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(String(repeating: "新", count: 12_000).utf8).write(to: logURL(in: directory))
            let preview = try AppLog.fileLogPreview()
            #expect(preview.truncated)
            #expect(preview.text.utf8.count <= 32 * 1024)
            #expect(preview.text.contains("[ProbeWidget] failure=unreachable"))
            #expect(try AppLog.fileLogContent().hasSuffix(preview.text))
            try AppLog.deleteFileLog()
            #expect(widget.content.isEmpty)
        }
    }

    @Test func deleteFileLogRemovesCurrentLogFile() async throws {
        try await withTemporaryFileLogging { _ in
            AppLog.info(.service, "log before delete")
            AppLog.flushFileLogsForTesting()

            try AppLog.deleteFileLog()

            #expect(FileManager.default.fileExists(atPath: AppLog.fileLogURL.path) == false)
            #expect(try AppLog.fileLogContent() == "")
        }
    }

    @Test func avatarImageLogsAreSkippedWhenDebugSwitchIsDisabled() async throws {
        try await withTemporaryFileLogging(avatarImageLogs: false) { _ in
            AvatarImageLoader(cookieBridge: CookieBridge()).loadAvatar(
                into: UIImageView(),
                postID: "avatar-log-test",
                avatarURL: nil
            )
            AppLog.flushFileLogsForTesting()

            let content = try AppLog.fileLogContent()
            #expect(content.contains("头像URL缺失或非法") == false)
        }
    }

    private func withTemporaryFileLogging(
        avatarImageLogs: Bool? = nil,
        _ body: (URL) throws -> Void
    ) async throws {
        try await FileLoggingTestGate.shared.withExclusiveAccess {
            let previousFileLoggingEnabled = NodeSeekDebugConfig.enableFileLogging
            let previousAvatarLoggingEnabled = NodeSeekDebugConfig.enableAvatarImageLogs
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer {
                try? FileManager.default.removeItem(at: directory)
                NodeSeekDebugConfig.enableFileLogging = previousFileLoggingEnabled
                NodeSeekDebugConfig.enableAvatarImageLogs = previousAvatarLoggingEnabled
                AppLog.setFileLogDirectoryForTesting(nil)
            }

            AppLog.setFileLogDirectoryForTesting(directory)
            NodeSeekDebugConfig.enableFileLogging = true
            if let avatarImageLogs {
                NodeSeekDebugConfig.enableAvatarImageLogs = avatarImageLogs
            }

            try body(directory)
        }
    }

    private func logURL(in directory: URL) -> URL {
        directory.appendingPathComponent("nodeseek.log")
    }
}
