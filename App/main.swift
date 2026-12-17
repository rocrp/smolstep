import AppKit

MainActor.assumeIsolated {
    _ = StepDocumentController()  // the first controller created becomes the shared one
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.mainMenu = MainMenu.make()
    withExtendedLifetime(delegate) { _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv) }
}
