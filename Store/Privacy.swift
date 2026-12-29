import AppKit

extension AppDelegate {
    @objc func showPrivacyPolicy(_ sender: Any?) {
        if let url = Bundle.main.url(forResource: "Privacy", withExtension: "txt") {
            NSWorkspace.shared.open(url)
        }
    }
}
