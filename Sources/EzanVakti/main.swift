import AppKit
import EzanCore
import ServiceManagement
import UserNotifications

struct District: Codable {
    let name: String
    let id: String
    let lat: Double
    let lon: Double
}

struct Province: Codable {
    let name: String
    let districts: [District]
}

private let turkish = Locale(identifier: "tr_TR")
private let turkeyTimeZone = TimeZone(identifier: "Europe/Istanbul")!

private func pretty(_ name: String) -> String { name.capitalized(with: turkish) }

private func dateFormatter(calendar: Calendar.Identifier, format: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = turkish
    formatter.calendar = Calendar(identifier: calendar)
    formatter.timeZone = turkeyTimeZone
    formatter.dateFormat = format
    return formatter
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate,
    UNUserNotificationCenterDelegate
{
    private static let defaultDistrictID = "9541"  // İstanbul merkez
    private static let kerahatPresets = [15, 20, 30, 40, 45, 50, 60]

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let locationMenu = NSMenu()
    private let longDate = dateFormatter(calendar: .gregorian, format: "d MMMM yyyy EEEE")
    private let hijriDate = dateFormatter(calendar: .islamicUmmAlQura, format: "d MMMM y")

    private var provinces: [Province] = []
    private var districtID = AppDelegate.defaultDistrictID
    private var timer: Timer?
    /// 0 ise kerahat uyarısı kapalıdır.
    private var kerahatMinutes = Schedule.defaultKerahatMinutes
    private var plannedNotificationsKey: String?
    private let hourMinute = dateFormatter(calendar: .gregorian, format: "HH:mm")

    /// `swift run` ile paketsiz çalışırken bildirim merkezi kullanılamaz.
    private var notificationCenter: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        provinces = loadProvinces()
        districtID = UserDefaults.standard.string(forKey: "districtID") ?? Self.defaultDistrictID
        if UserDefaults.standard.object(forKey: "kerahatMinutes") != nil {
            kerahatMinutes = max(0, UserDefaults.standard.integer(forKey: "kerahatMinutes"))
        }
        notificationCenter?.delegate = self
        requestNotificationPermission()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        rebuildLocationMenu()

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(tick), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [Notification.Name.NSSystemClockDidChange, .NSCalendarDayChanged] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(tick), name: name, object: nil)
        }
        tick()
    }

    // MARK: Geri sayım

    private func currentDistrict() -> (province: Province, district: District)? {
        for province in provinces {
            if let district = province.districts.first(where: { $0.id == districtID }) {
                return (province, district)
            }
        }
        return nil
    }

    private func schedule(around now: Date) -> Schedule {
        guard let district = currentDistrict()?.district else { return Schedule() }
        return Schedule(
            around: now, at: Coordinate(latitude: district.lat, longitude: district.lon))
    }

    @objc private func tick() {
        timer?.invalidate()
        let now = Date()

        let schedule = schedule(around: now)
        let inKerahat = schedule.kerahat(at: now, minutes: kerahatMinutes) != nil

        var delay: TimeInterval = 60
        if let next = schedule.next(after: now) {
            setStatusTitle(
                "\(next.prayer.dativeTitle) \(remainingText(from: now, to: next.date))",
                kerahat: inKerahat)
            delay = secondsUntilDisplayChange(from: now, to: next.date) + 0.05
        } else {
            setStatusTitle("Ezan –", kerahat: inKerahat)
        }
        if let change = schedule.nextKerahatChange(after: now, minutes: kerahatMinutes) {
            delay = min(delay, change.timeIntervalSince(now) + 0.05)
        }
        planKerahatNotifications(schedule, now: now)

        let newTimer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.tick() }
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    /// Kerahat vaktinde vakit adının soluna kırmızı nokta konur.
    private func setStatusTitle(_ text: String, kerahat: Bool) {
        guard let button = statusItem.button else { return }
        guard kerahat else {
            button.attributedTitle = NSAttributedString(string: "")
            button.title = text
            return
        }
        let font = NSFont.menuBarFont(ofSize: 0)
        let title = NSMutableAttributedString(
            string: "● ", attributes: [.foregroundColor: NSColor.systemRed, .font: font])
        title.append(NSAttributedString(string: text, attributes: [.font: font]))
        button.attributedTitle = title
    }

    // MARK: Kerahat bildirimi

    private func requestNotificationPermission() {
        guard kerahatMinutes > 0, let center = notificationCenter else { return }
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            guard granted else { return }
            DispatchQueue.main.async {
                self?.plannedNotificationsKey = nil
                self?.tick()
            }
        }
    }

    /// Bugünün ve yarının kerahat başlangıçları için bildirim kurar. Konum, süre ya da gün
    /// değişmedikçe yeniden kurmaz.
    private func planKerahatNotifications(_ schedule: Schedule, now: Date) {
        guard let center = notificationCenter else { return }
        let key = "\(districtID)|\(kerahatMinutes)|\(schedule.day(for: now)?.date ?? "")"
        guard key != plannedNotificationsKey else { return }
        plannedNotificationsKey = key

        center.removeAllPendingNotificationRequests()
        for window in schedule.allKerahatWindows(minutes: kerahatMinutes) where window.start > now {
            let content = UNMutableNotificationContent()
            content.title = "Kerahat vakti girdi"
            content.body =
                "\(window.kind.title) kerahati \(timeWithDative(hourMinute.string(from: window.end))) kadar sürer."
            content.sound = .default
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second], from: window.start)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let id = "kerahat-\(Int(window.start.timeIntervalSince1970))"
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    /// Uygulama öndeyken de bildirim sağ üstte görünsün.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    private func setKerahatMinutes(_ minutes: Int) {
        kerahatMinutes = minutes
        UserDefaults.standard.set(minutes, forKey: "kerahatMinutes")
        requestNotificationPermission()
        tick()
    }

    @objc private func selectKerahatMinutes(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        setKerahatMinutes(minutes)
    }

    @objc private func customKerahatMinutes() {
        let alert = NSAlert()
        alert.messageText = "Kerahat süresi"
        alert.informativeText = "Güneş doğduktan sonra, öğle ve akşam vaktinden önce kaç dakika sayılsın? (1–120)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
        field.stringValue = String(kerahatMinutes > 0 ? kerahatMinutes : Schedule.defaultKerahatMinutes)
        alert.accessoryView = field
        alert.addButton(withTitle: "Kaydet")
        alert.addButton(withTitle: "Vazgeç")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn,
            let minutes = Int(field.stringValue.trimmingCharacters(in: .whitespaces)),
            (1...120).contains(minutes)
        else { return }
        setKerahatMinutes(minutes)
    }

    private func kerahatMenuItem() -> NSMenuItem {
        let title = kerahatMinutes > 0 ? "Kerahat süresi: \(kerahatMinutes) dk" : "Kerahat uyarısı: kapalı"
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for minutes in [0] + Self.kerahatPresets {
            let row = NSMenuItem(
                title: minutes == 0 ? "Kapalı" : "\(minutes) dk",
                action: #selector(selectKerahatMinutes(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = minutes
            row.state = minutes == kerahatMinutes ? .on : .off
            sub.addItem(row)
            if minutes == 0 { sub.addItem(.separator()) }
        }
        sub.addItem(.separator())
        let custom = NSMenuItem(
            title: "Özel…", action: #selector(customKerahatMinutes), keyEquivalent: "")
        custom.target = self
        custom.state =
            kerahatMinutes > 0 && !Self.kerahatPresets.contains(kerahatMinutes) ? .on : .off
        sub.addItem(custom)
        item.submenu = sub
        return item
    }

    private func loadProvinces() -> [Province] {
        guard let url = Bundle.main.url(forResource: "locations", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let list = try? JSONDecoder().decode([Province].self, from: data)
        else { return [] }
        return list
    }

    // MARK: Menü

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menu.removeAllItems()
        let now = Date()
        let schedule = schedule(around: now)

        if let day = schedule.day(for: now) {
            menu.addItem(infoItem(longDate.string(from: now)))
            menu.addItem(infoItem(hijriDate.string(from: now)))
            menu.addItem(.separator())
            let next = schedule.next(after: now)
            let nextIsToday = next.map { schedule.moment(of: $0.prayer, on: day) == $0.date } ?? false
            for prayer in Prayer.allCases {
                menu.addItem(timeRow(prayer, time: day.time(of: prayer),
                                     highlighted: nextIsToday && next?.prayer == prayer))
            }
            if let window = schedule.kerahat(at: now, minutes: kerahatMinutes) {
                menu.addItem(.separator())
                let item = infoItem("")
                let font = NSFont.menuFont(ofSize: 0)
                let text = NSMutableAttributedString(
                    string: "● ", attributes: [.foregroundColor: NSColor.systemRed, .font: font])
                text.append(NSAttributedString(
                    string: "Kerahat vakti · \(timeWithDative(hourMinute.string(from: window.end))) kadar",
                    attributes: [.foregroundColor: NSColor.labelColor, .font: font]))
                item.attributedTitle = text
                menu.addItem(item)
            }
        } else {
            menu.addItem(infoItem("Konum okunamadı, listeden yeniden seç."))
        }

        menu.addItem(.separator())
        let location = NSMenuItem(title: currentLocationTitle(), action: nil, keyEquivalent: "")
        location.submenu = locationMenu
        menu.addItem(location)
        menu.addItem(kerahatMenuItem())

        let login = NSMenuItem(
            title: "Oturum açılınca başlat", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "Çıkış", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func infoItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func timeRow(_ prayer: Prayer, time: String, highlighted: Bool) -> NSMenuItem {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 150)]
        let size = NSFont.menuFont(ofSize: 0).pointSize
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: "\(prayer.title)\t\(time)",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(
                    ofSize: size, weight: highlighted ? .bold : .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ])
        // Pasif öğeleri macOS grileştirir; vakitler okunaklı kalsın diye etkin tutulur.
        item.target = self
        item.action = #selector(timeRowClicked)
        return item
    }

    @objc private func timeRowClicked() {}

    private func currentLocationTitle() -> String {
        guard let current = currentDistrict() else { return "Konum seç" }
        let il = pretty(current.province.name)
        let ilce = pretty(current.district.name)
        return il == ilce ? il : "\(ilce), \(il)"
    }

    private func rebuildLocationMenu() {
        locationMenu.removeAllItems()
        for province in provinces {
            let item = NSMenuItem(title: pretty(province.name), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for district in province.districts {
                let row = NSMenuItem(
                    title: pretty(district.name), action: #selector(selectDistrict(_:)),
                    keyEquivalent: "")
                row.target = self
                row.representedObject = district.id
                row.state = district.id == districtID ? .on : .off
                sub.addItem(row)
            }
            item.submenu = sub
            item.state = province.districts.contains { $0.id == districtID } ? .mixed : .off
            locationMenu.addItem(item)
        }
    }

    @objc private func selectDistrict(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, id != districtID else { return }
        districtID = id
        UserDefaults.standard.set(id, forKey: "districtID")
        rebuildLocationMenu()
        tick()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Başlangıç ayarı değiştirilemedi"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
