import AppKit
import ServiceManagement

@MainActor final class LoginItem: NSObject, NSMenuDelegate {
    let option = NSMenuItem()
    let settings = NSMenuItem()
    private let service = SMAppService.mainApp
    private var changing = false
    private var message: String?

    func add(to menu: NSMenu) {
        option.title = "登录时打开小龙娘"
        option.target = self
        option.action = #selector(toggle)
        settings.title = "打开系统登录项设置…"
        settings.target = self
        settings.action = #selector(openSettings)
        menu.addItem(option)
        menu.addItem(settings)
        menu.delegate = self
        refresh()
    }

    func firstRun() {
        let key = "loginItemInitialChoiceV2"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if service.status != .enabled && service.status != .requiresApproval { register() }
        refresh()
    }

    private func register() {
        do { try service.register(); message = nil }
        catch { message = error.localizedDescription }
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    private func refresh() {
        option.state = service.status == .enabled ? .on : service.status == .requiresApproval ? .mixed : .off
        settings.isHidden = service.status != .requiresApproval && message == nil
        settings.toolTip = message
        option.toolTip = message
        if service.status == .requiresApproval { settings.title = "需要批准 · 打开系统登录项设置…" }
        else { settings.title = "打开系统登录项设置…" }
    }

    @objc private func openSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc func toggle() {
        guard !changing else { return }
        if service.status != .enabled && service.status != .requiresApproval { register(); refresh(); return }
        changing = true
        Task {
            defer { changing = false; refresh() }
            do { try await service.unregister(); message = nil }
            catch { message = error.localizedDescription }
        }
    }
}
