import CloudKit
import UIKit

/// Gives every scene `ShareAcceptingSceneDelegate`, the only way a SwiftUI app learns that the
/// learner opened an iCloud share link (Info.plist `CKSharingSupported` lets the system launch the app).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = ShareAcceptingSceneDelegate.self
        return configuration
    }
}

final class ShareAcceptingSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// A link that launched the app arrives with the scene's connection options
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            ShareInvitationInbox.shared.receive(metadata)
        }
    }

    /// A link opened while the app runs
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        ShareInvitationInbox.shared.receive(cloudKitShareMetadata)
    }
}
