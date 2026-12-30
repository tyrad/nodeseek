//
//  AppDelegate.swift
//  nodeseek
//
//  Created by mist on 2026/4/27.
//

import CloudKit
import UIKit
import UserNotifications

class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    private(set) var logoutCleanup: Task<Void, Never>?
    private(set) var accountLaunchPreparation: Task<Void, Never>?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if #unavailable(iOS 26.0) {
            // 旧版系统默认蓝色与阅读界面不一致，导航图标统一跟随明暗主题。
            UINavigationBar.appearance().tintColor = .label
        }
        let pendingLogout = DefaultSettingsSessionManager().startPendingCleanup()
        logoutCleanup = pendingLogout
        accountLaunchPreparation = Task { @MainActor in
            await pendingLogout?.value
            await AccountsModule.prepareAtLaunch()
        }
        UNUserNotificationCenter.current().delegate = self
        CrashReportService.configure()
        ProbeSharedStorage.prepareAtLaunch()
        ProbeWidgetLog().setEnabled(NodeSeekDebugConfig.enableFileLogging)
        HotListService.syncWidgetSources()
        if NSClassFromString("XCTestCase") == nil {
            CollectionFolderCloudSync.shared.start()
        }
        ImageDiskCacheMaintenance.shared.start()
        AvatarCacheMigration.migrateIfNeeded()
        return true
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        HiddenWebViewPageActionScheduler.notificationRead.releaseIfIdle()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushNotificationTokenStore.shared.update(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushNotificationTokenStore.shared.updateRegistrationError(error)
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        if #available(iOS 17, *) { completionHandler(.noData); return }
        guard CollectionFolderCloudSync.shared.enabled, CollectionFolderCloudSync.shared.isCloudSupported else {
            completionHandler(.noData)
            return
        }
        if CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == LegacyCollectionFolderCloudDriver.subscriptionID {
            CollectionFolderCloudSync.shared.processLegacyPush(completionHandler)
        } else {
            completionHandler(.noData)
        }
    }

    // MARK: UISceneSession Lifecycle

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Called when a new scene session is being created.
        // Use this method to select a configuration to create the new scene with.
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        if PushNotificationForegroundEcho.isEcho(userInfo) {
            completionHandler([.banner, .sound, .list])
            return
        }
        if let testID = PushTestMessage.id(in: userInfo) {
            // 诊断页的测试推送要显示系统送达的原件，不补发本地通知，也不触发消息刷新。
            NotificationCenter.default.post(name: .pushTestDidArrive, object: testID)
            completionHandler([.banner, .sound, .list])
            return
        }
        // 推送不带未读数，收到原始推送时让各处重新查询；本地回显不重复触发。
        // 带上推送内容，私信会话页据此判断是不是当前对话的消息。
        NotificationCenter.default.post(name: .nodeSeekRemoteNotificationDidArrive, object: nil, userInfo: userInfo)
        if UIApplication.shared.applicationState == .active {
            if PushNotificationForegroundEcho.shouldEcho(userInfo, visibleConversation: DirectMessageViewController.visibleConversation) {
                PushNotificationForegroundEcho.schedule(from: notification)
            }
            completionHandler([])
            return
        }
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            if let testID = PushTestMessage.id(in: response.notification.request.content.userInfo) {
                NotificationCenter.default.post(name: .pushTestDidArrive, object: testID)
            }
            PushNotificationDeepLink.handle(response)
            completionHandler()
        }
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Called when the user discards a scene session.
        // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
        // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
    }
}
