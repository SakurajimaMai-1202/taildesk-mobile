import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    override init() {
        // 啟動時間量測用：行程起始時間讀不到時，拿這個時間點當起點
        PerfProbe.markAppDelegateCreated()
        super.init()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        true
    }

    // Info.plist 的 scene manifest 沒有列設定，所以由這裡指定 SceneDelegate
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        // 整個 App 固定深色
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = Theme.Color.bg
        window.rootViewController = MainViewController()
        window.makeKeyAndVisible()
        self.window = window
    }
}
