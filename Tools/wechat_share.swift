// The WeChat extension owns recipient selection. Never infer delivery from a handoff.
import AppKit

final class ShareHost: NSObject, NSSharingServiceDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 110),
                          styleMask: [.titled], backing: .buffered, defer: false)

    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope scope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        return window
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        exit(0)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        let failure = error as NSError
        exit(failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError ? 2 : 3)
    }

    func present(_ target: String) {
        window.title = "会话簿 · 发送到微信"
        let label = NSTextField(wrappingLabelWithString: "请在微信里核对账号并选择收件人。网页当前会话为\n" + target)
        label.frame = NSRect(x: 20, y: 12, width: 500, height: 80)
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byTruncatingMiddle
        window.contentView?.addSubview(label)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let mode = CommandLine.arguments.dropFirst().first
struct Request: Decodable {
    let paths: [String]
    let target: String
}
guard let request = try? JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile()) else { exit(4) }
let files = request.paths.map { URL(fileURLWithPath: $0) as NSURL }
guard (1...9).contains(files.count),
      let service = NSSharingService(named: .init("com.tencent.xinWeChat.WeChatMacShare")) else { exit(4) }
guard service.canPerform(withItems: files) else { exit(5) }
if mode == "--probe" { exit(0) }
guard mode == "--share", !request.target.isEmpty else { exit(4) }
let host = ShareHost()
service.delegate = host
host.present(request.target)
DispatchQueue.main.async { service.perform(withItems: files) }
DispatchQueue.main.asyncAfter(deadline: .now() + 300) { exit(3) }
app.run()
exit(3)
