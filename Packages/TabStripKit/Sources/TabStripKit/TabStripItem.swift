extension TabStrip {
    /// id 在一组显示项中唯一，title 为调用方提供的最终显示文字。
    public struct Item {
        public let id: String
        public let title: String
        public let accessibilityIdentifier: String?

        public init(id: String, title: String, accessibilityIdentifier: String? = nil) {
            self.id = id
            self.title = title
            self.accessibilityIdentifier = accessibilityIdentifier
        }
    }
}
