import Foundation

/// 问问 reads Google Play's ratings and the reviews the phone keeps (`ReviewsTool`, shared with the App Store).
extension GooglePlayConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(ReviewsTool())] }
}
