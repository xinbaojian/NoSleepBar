import AppKit

/// 菜单栏图标与右键菜单控制器，含定时自动关闭。
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let power = PowerAssertionManager.shared

    private let statusMenuItem = NSMenuItem(title: "状态：已关闭", action: nil, keyEquivalent: "")
    private let toggleMenuItem = NSMenuItem(title: "开启常亮", action: #selector(toggle), keyEquivalent: "")
    private let durationMenuItem = NSMenuItem(title: "开启时长", action: nil, keyEquivalent: "")
    private let durationSubmenu = NSMenu()
    private let autoLaunchMenuItem = NSMenuItem(title: "开机自启", action: #selector(toggleAutoLaunch), keyEquivalent: "")
    private let quitMenuItem = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")

    // 倒计时：到期绝对时间（Unix 时间戳）与定时器。
    private var expiryTimestamp: TimeInterval = 0
    private var countdownTimer: Timer?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        setupMenu()
        setupStatusItem()
        refresh()
    }

    deinit {
        countdownTimer?.invalidate()
    }

    // MARK: - 初始化

    /// 根据状态生成菜单栏图标：关闭为 moon，开启为 sun.max.fill。
    private func icon(isOn: Bool) -> NSImage? {
        let name = isOn ? "sun.max.fill" : "moon"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.image = icon(isOn: false)
        // 不使用系统 toolTip：LSUIElement 应用的状态栏按钮一旦挂载 tooltip，
        // 鼠标移出事件无法稳定投递，气泡会残留且无法消除。改用无障碍标签承载说明。
        button.toolTip = nil
        // 同时接收左右键，在 action 中区分处理。
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func setupMenu() {
        menu.delegate = self

        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(NSMenuItem.separator())

        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        // 时长子菜单
        for option in DurationOption.allCases {
            let item = NSMenuItem(title: option.title, action: #selector(selectDuration(_:)), keyEquivalent: "")
            item.target = self
            item.tag = option.rawValue
            item.state = option.rawValue == Preferences.shared.durationSeconds ? .on : .off
            durationSubmenu.addItem(item)
        }
        durationMenuItem.submenu = durationSubmenu
        menu.addItem(durationMenuItem)

        autoLaunchMenuItem.target = self
        menu.addItem(autoLaunchMenuItem)
        menu.addItem(NSMenuItem.separator())

        quitMenuItem.target = self
        menu.addItem(quitMenuItem)
    }

    // MARK: - 交互

    /// 左键点击直接切换，右键点击弹出菜单。
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let eventType = NSApp.currentEvent?.type
        if eventType == .rightMouseUp {
            showMenu()
        } else {
            toggle()
        }
    }

    /// 由系统托管菜单定位：临时挂载 menu 并模拟点击，菜单会紧贴图标下方对齐。
    /// 自定义 popUp(at:) 需自行给锚点，AppKit 会把阴影与边距一并计入，导致明显垂直偏移。
    private func showMenu() {
        statusItem.menu = menu
        // 菜单跟踪是模态循环，此调用在菜单关闭后才返回。
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: - NSMenuDelegate

    /// 菜单关闭后立即摘除，恢复左键点击切换的默认行为。
    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    @objc private func toggle() {
        if power.isEnabled {
            turnOff()
        } else {
            if power.enable() {
                Preferences.shared.isEnabled = true
                startCountdown(seconds: Preferences.shared.durationSeconds)
            }
        }
        refresh()
    }

    /// 选择时长：立即更新菜单勾选；若已开启则按新时长重新计时。
    @objc private func selectDuration(_ sender: NSMenuItem) {
        let seconds = sender.tag
        Preferences.shared.durationSeconds = seconds
        if power.isEnabled {
            startCountdown(seconds: seconds)
        }
        refresh()
    }

    @objc private func toggleAutoLaunch() {
        let newValue = !LoginItemManager.shared.isEnabled
        LoginItemManager.shared.setEnabled(newValue)
        refresh()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - 定时逻辑

    /// 按给定时长启动/重启倒计时。seconds = 0 表示不限时，清除倒计时。
    private func startCountdown(seconds: Int) {
        countdownTimer?.invalidate()
        countdownTimer = nil

        guard seconds > 0 else {
            expiryTimestamp = 0
            Preferences.shared.expiryTimestamp = 0
            return
        }

        let expiry = Date().timeIntervalSince1970 + TimeInterval(seconds)
        expiryTimestamp = expiry
        Preferences.shared.expiryTimestamp = expiry

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    /// 每秒检查是否到期，并刷新菜单栏剩余时间。
    @objc private func tick() {
        guard power.isEnabled, expiryTimestamp > 0 else { return }
        let remaining = Int(expiryTimestamp - Date().timeIntervalSince1970)
        if remaining <= 0 {
            turnOff()
            refresh()
        } else {
            updateRemainingUI(remaining)
        }
    }

    /// 关闭常亮：释放断言、清除倒计时并落盘。
    private func turnOff() {
        power.disable()
        Preferences.shared.isEnabled = false
        countdownTimer?.invalidate()
        countdownTimer = nil
        expiryTimestamp = 0
        Preferences.shared.expiryTimestamp = 0
    }

    /// 由 AppDelegate 在启动时调用：若上次处于开启态，恢复断言与剩余倒计时。
    func applyInitialState() {
        guard Preferences.shared.isEnabled else {
            refresh()
            return
        }

        let savedExpiry = Preferences.shared.expiryTimestamp
        // 若存在倒计时且已过期，则保持关闭并清理状态。
        if savedExpiry > 0 && savedExpiry <= Date().timeIntervalSince1970 {
            Preferences.shared.isEnabled = false
            Preferences.shared.expiryTimestamp = 0
            refresh()
            return
        }

        if power.enable() {
            if savedExpiry > 0 {
                expiryTimestamp = savedExpiry
                startCountdownWithExpiry(savedExpiry)
            }
        }
        refresh()
    }

    /// 使用已有的到期时间戳恢复倒计时（重启场景）。
    private func startCountdownWithExpiry(_ expiry: TimeInterval) {
        countdownTimer?.invalidate()
        countdownTimer = nil
        expiryTimestamp = expiry
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    /// 退出时释放断言，但保留开关偏好与到期时间，供开机自启后恢复剩余时长。
    func releaseOnQuit() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        power.disable()
    }

    // MARK: - UI 刷新

    /// 刷新图标、菜单文案与时长勾选，UI 与断言状态同源。
    func refresh() {
        let isOn = power.isEnabled
        let remaining: Int? = (isOn && expiryTimestamp > 0)
            ? max(0, Int(expiryTimestamp - Date().timeIntervalSince1970))
            : nil

        if let button = statusItem.button {
            button.image = icon(isOn: isOn)
            // 菜单栏只保留图标：每秒变化的倒计时标题会改变按钮宽度，导致菜单栏图标左右跳动。
            button.attributedTitle = NSAttributedString(string: "")
            updateAccessibility(isOn: isOn, remaining: remaining)
        }

        if let remaining {
            statusMenuItem.title = "状态：已开启 · 剩余 \(formatDuration(remaining))"
        } else {
            statusMenuItem.title = isOn ? "状态：已开启（不限时）" : "状态：已关闭（系统默认）"
        }

        toggleMenuItem.title = isOn ? "关闭常亮" : "开启常亮"

        let currentDuration = Preferences.shared.durationSeconds
        for item in durationSubmenu.items {
            item.state = item.tag == currentDuration ? .on : .off
        }

        autoLaunchMenuItem.state = LoginItemManager.shared.isEnabled ? .on : .off
    }

    /// 仅更新无障碍信息（每秒调用），不触碰 toolTip，避免系统气泡浮层残留。
    private func updateAccessibility(isOn: Bool, remaining: Int?) {
        guard let button = statusItem.button else { return }
        if let remaining {
            button.setAccessibilityLabel("常亮已开启，剩余 \(formatDuration(remaining))")
        } else {
            button.setAccessibilityLabel(isOn ? "常亮已开启，不限时" : "常亮已关闭")
        }
        button.setAccessibilityHelp(isOn ? "点击关闭常亮，右键打开菜单" : "点击开启常亮，右键打开菜单")
    }

    /// 每秒仅刷新菜单内状态文案与无障碍信息；菜单栏图标保持不变，避免宽度抖动。
    private func updateRemainingUI(_ remaining: Int) {
        updateAccessibility(isOn: true, remaining: remaining)
        statusMenuItem.title = "状态：已开启 · 剩余 \(formatDuration(remaining))"
    }

    /// 将秒数格式化为 X小时X分 / X分X秒 / X秒。
    private func formatDuration(_ totalSeconds: Int) -> String {
        let seconds = max(0, totalSeconds)
        if seconds >= 3600 {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            return m > 0 ? "\(h)小时\(m)分" : "\(h)小时"
        }
        if seconds >= 60 {
            let m = seconds / 60
            let s = seconds % 60
            return s > 0 ? "\(m)分\(s)秒" : "\(m)分"
        }
        return "\(seconds)秒"
    }
}
