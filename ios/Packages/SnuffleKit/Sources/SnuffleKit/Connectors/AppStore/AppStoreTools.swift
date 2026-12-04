import Foundation

/// 问问 reads the App Store's ratings and the reviews the phone keeps (`ReviewsTool`, shared with Google Play).
extension AppStoreConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(ReviewsTool())] }
}
