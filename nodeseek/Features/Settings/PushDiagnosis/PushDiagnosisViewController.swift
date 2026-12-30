import UIKit

/// 推送诊断：一键检测本机，手动核对 ns-apns，再由手机直接给自己发一条真实推送。
final class PushDiagnosisViewController: UIViewController {
    let timeline = PushDiagnosisTimelineView()
    private let model: PushDiagnosisModel
    let checkButton = UIButton(type: .system)
    private var wasChecking = false

    init(model: PushDiagnosisModel? = nil) {
        self.model = model ?? PushDiagnosisModel()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = PushNotificationL10n.text("push.diagnosis.title")
        view.backgroundColor = .systemBackground
        setupLayout()
        if #available(iOS 27.1, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Self, _) in
                self.updateCheckButton()
            }
        }
        timeline.onAction = { [weak self] in self?.perform($0) }
        model.onChange = { [weak self] in self?.render() }
        NotificationCenter.default.addObserver(self, selector: #selector(render),
                                               name: AppTextSizeSettings.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidBecomeActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        render()
    }

    private func setupLayout() {
        checkButton.translatesAutoresizingMaskIntoConstraints = false
        checkButton.accessibilityIdentifier = "push-diagnosis-check"
        checkButton.addAction(UIAction { [weak self] _ in self?.model.runCheck() }, for: .touchUpInside)

        let scrollView = UIScrollView()
        scrollView.alwaysBounceVertical = true
        scrollView.accessibilityIdentifier = "push-diagnosis-scroll-view"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        timeline.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView(arrangedSubviews: [scrollView, checkButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        scrollView.addSubview(timeline)
        let safeArea = view.safeAreaLayoutGuide
        let content = scrollView.contentLayoutGuide
        // 竖栏隐藏按钮时，允许系统把按钮高度收为零。
        let minimumHeight = checkButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        minimumHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            checkButton.widthAnchor.constraint(equalTo: view.readableContentGuide.widthAnchor),
            minimumHeight,
            timeline.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            timeline.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            timeline.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            timeline.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    @objc private func render() {
        timeline.update(PushDiagnosisPresentation.steps(for: model))
        updateCheckButton()
        if wasChecking, !model.isChecking {
            UIAccessibility.post(notification: .layoutChanged, argument: timeline.stepViews.first?.titleLabel)
        }
        wasChecking = model.isChecking
    }

    private func updateCheckButton() {
        let key = model.isChecking ? "push.diagnosis.checking" : "push.diagnosis.check"
        if #available(iOS 27.1, *), traitCollection.verticalBarEdge != .unspecified {
            checkButton.isHidden = true
            let item = UIBarButtonItem(title: PushNotificationL10n.text(key), image: UIImage(systemName: "stethoscope"),
                                       primaryAction: UIAction { [weak self] _ in self?.model.runCheck() })
            item.isEnabled = !model.isChecking
            item.accessibilityIdentifier = "push-diagnosis-check"
            navigationItem.rightBarButtonItem = item
            return
        }
        navigationItem.rightBarButtonItem = nil
        checkButton.isHidden = false
        var configuration = UIButton.Configuration.filled()
        configuration.title = PushNotificationL10n.text(key)
        configuration.setTitleFont(AppTypography.font(basePointSize: 17, weight: .semibold))
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .large
        configuration.showsActivityIndicator = model.isChecking
        configuration.imagePadding = 8
        checkButton.configuration = configuration
        checkButton.isEnabled = !model.isChecking
    }

    @objc private func appDidBecomeActive() {
        model.appDidBecomeActive()
    }

    private func perform(_ action: PushDiagnosisStep.Action) {
        switch action {
        case .enableNotifications:
            model.requestAuthorization()
        case .openSystemSettings:
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        case .sendTest, .resendTest:
            model.sendTest()
        case .copyToken:
            model.copyToken()
            UIAccessibility.post(notification: .announcement, argument: PushNotificationL10n.text("push.settings.toast.copied"))
        case .openGuide:
            UIApplication.shared.open(PushNotificationSettingsCopy.nsApnsGuideURL)
        }
    }
}
