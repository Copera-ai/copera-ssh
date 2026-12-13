import Foundation

/// Display branding read from the bundle. The name is set once in brand/brand.json and
/// reaches Info.plist through the `APP_NAME` build setting, so code never hard-codes it.
public enum AppBrand {
    /// `CFBundleDisplayName`, then `CFBundleName`, then the process name.
    public static func displayName(bundle: Bundle = .main) -> String {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = bundle.object(forInfoDictionaryKey: key) as? String, !value.isEmpty {
                return value
            }
        }
        return ProcessInfo.processInfo.processName
    }
}
