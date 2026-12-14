import AppKit

/// The menu behind the gear. Built fresh each time it opens.
@MainActor
final class SettingsMenu: NSObject {
    private final class Item: NSMenuItem {
        let run: () -> Void
        init(_ title: String, isOn: Bool, run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(SettingsMenu.pick), keyEquivalent: "")
            state = isOn ? .on : .off
        }
        required init(coder: NSCoder) { fatalError("not used") }
    }

    let menu = NSMenu()
    private var current: NSMenu
    override init() { current = menu }

    @objc private func pick(_ item: NSMenuItem) { (item as? Item)?.run() }

    func add(_ title: String, isOn: Bool = false, _ run: @escaping () -> Void) {
        let item = Item(title, isOn: isOn, run: run)
        item.target = self
        current.addItem(item)
    }
    func label(_ title: String) { current.addItem(withTitle: title, action: nil, keyEquivalent: "") }
    func line() { current.addItem(.separator()) }
    func submenu(_ title: String, _ fill: () -> Void) {
        let item = current.addItem(withTitle: title, action: nil, keyEquivalent: ""), outer = current
        current = NSMenu(title: title)
        fill()
        item.submenu = current
        current = outer
    }
}
