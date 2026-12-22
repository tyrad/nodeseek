//
//  LogFileViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/2.
//

import UIKit

final class LogFileViewController: UIViewController {
    private var readTask: Task<Void, Never>?
    private var copyTask: Task<Void, Never>?

    deinit {
        readTask?.cancel()
        copyTask?.cancel()
    }

    private let textView: UITextView = {
        let textView = UITextView()
        textView.font = AppTypography.monospacedFont(basePointSize: 12)
        textView.textColor = ReadingColors.text
        textView.backgroundColor = UIColor.systemBackground
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        textView.accessibilityIdentifier = "log-file-content-text-view"
        textView.translatesAutoresizingMaskIntoConstraints = false
        return textView
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = AppL10n.text("文件日志")
        view.backgroundColor = UIColor.systemBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItems = [
            makeBarButton(
                systemName: "trash",
                accessibilityLabel: AppL10n.text("删除文件日志"),
                action: #selector(deleteButtonTapped),
                tintColor: .systemRed
            ),
            makeBarButton(
                systemName: "doc.on.doc",
                accessibilityLabel: AppL10n.text("复制文件日志"),
                action: #selector(copyButtonTapped)
            ),
            makeBarButton(
                systemName: "arrow.clockwise",
                accessibilityLabel: AppL10n.text("刷新文件日志"),
                action: #selector(refreshButtonTapped)
            )
        ]

        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        reloadContent()
    }

    private func makeBarButton(
        systemName: String,
        accessibilityLabel: String,
        action: Selector,
        tintColor: UIColor? = nil
    ) -> UIBarButtonItem {
        let button = UIBarButtonItem(
            image: UIImage(systemName: systemName),
            style: .plain,
            target: self,
            action: action
        )
        button.accessibilityLabel = accessibilityLabel
        button.tintColor = tintColor
        return button
    }

    @objc private func refreshButtonTapped() {
        reloadContent()
    }

    @objc private func copyButtonTapped() {
        guard NodeSeekDebugConfig.enableFileLogging else {
            UIPasteboard.general.string = textView.text
            return
        }
        copyTask?.cancel()
        copyTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let pathLine = "路径：\(AppLog.fileLogURL.path)"
                    let content = try AppLog.fileLogContent()
                    return content.isEmpty ? AppL10n.format("暂无文件日志\n%@", pathLine) : "\(pathLine)\n\n\(content)"
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let content):
                UIPasteboard.general.string = content
            case .failure(let error):
                textView.text = error.localizedDescription
            }
        }
    }

    @objc private func deleteButtonTapped() {
        let alert = UIAlertController(
            title: AppL10n.text("删除日志文件？"),
            message: AppL10n.text("将删除当前文件日志，操作不可撤销。"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: AppL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: AppL10n.text("删除"), style: .destructive) { [weak self] _ in
            self?.deleteLogFile()
        })
        present(alert, animated: true)
    }

    private func deleteLogFile() {
        readTask?.cancel()
        copyTask?.cancel()
        do {
            try AppLog.deleteFileLog()
            reloadContent()
        } catch {
            textView.text = AppL10n.format("删除文件日志失败：%@", error.localizedDescription)
        }
    }

    private func reloadContent() {
        readTask?.cancel()
        let enabled = NodeSeekDebugConfig.enableFileLogging
        readTask = Task { [weak self] in
            let (path, result) = await Task.detached(priority: .userInitiated) {
                let path = AppLog.fileLogURL.path
                return (path, Result { enabled ? try AppLog.fileLogPreview() : ("", false) })
            }.value
            guard let self, !Task.isCancelled else { return }
            let pathLine = AppL10n.format("路径：%@", path)
            guard enabled else {
                textView.text = AppL10n.format("文件日志未开启\n%@\n\n可在设置中打开“记录日志”，新的 AppLog 记录会写入这里。", pathLine)
                return
            }
            switch result {
            case .success(let preview):
                let (content, truncated) = preview
                let heading = truncated ? NSLocalizedString("settings.log.recentPreview", comment: "") : pathLine
                textView.text = content.isEmpty ? AppL10n.format("暂无文件日志\n%@", pathLine) : "\(heading)\n\n\(content)"
                scrollToBottom()
            case .failure(let error):
                textView.text = AppL10n.format("读取文件日志失败：%1$@\n%2$@", error.localizedDescription, pathLine)
            }
        }
    }

    private func scrollToBottom() {
        let textLength = (textView.text as NSString).length
        guard textLength > 0 else { return }
        let bottomRange = NSRange(location: textLength - 1, length: 1)
        DispatchQueue.main.async { [weak self] in
            self?.textView.scrollRangeToVisible(bottomRange)
        }
    }
}
