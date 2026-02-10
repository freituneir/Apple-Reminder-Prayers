import Foundation
import ObjectiveC

// MARK: - ReminderKit Bridge

/// Loads Apple's private ReminderKit framework and provides typed access to its API.
/// This uses dlopen + ObjC runtime to call undocumented classes for the "urgent" alarm feature.
struct ReminderKitBridge {
    let storeClass: NSObject.Type
    let saveRequestClass: NSObject.Type
    let alarmDateTriggerClass: NSObject.Type?
    let store: NSObject

    init() throws {
        // Load private frameworks
        guard dlopen("/System/Library/PrivateFrameworks/ReminderKit.framework/Versions/A/ReminderKit", RTLD_NOW) != nil else {
            throw BridgeError.frameworkNotFound("ReminderKit")
        }
        _ = dlopen("/System/Library/PrivateFrameworks/ReminderKitInternal.framework/Versions/A/ReminderKitInternal", RTLD_NOW)

        guard let sc = NSClassFromString("REMStore") as? NSObject.Type else {
            throw BridgeError.classNotFound("REMStore")
        }
        guard let src = NSClassFromString("REMSaveRequest") as? NSObject.Type else {
            throw BridgeError.classNotFound("REMSaveRequest")
        }
        self.storeClass = sc
        self.saveRequestClass = src
        self.alarmDateTriggerClass = NSClassFromString("REMAlarmDateTrigger") as? NSObject.Type

        // Create user-interactive store
        let s = sc.perform(NSSelectorFromString("alloc")).takeUnretainedValue() as! NSObject
        _ = s.perform(NSSelectorFromString("initUserInteractive:"), with: true as NSNumber)
        self.store = s
    }

    // MARK: - Fetch

    /// Fetch reminders. Pass `completedFilter: false` for incomplete only, `true` for completed only, `nil` for all.
    func fetchReminders(title: String? = nil, completedFilter: Bool? = nil) throws -> [NSObject] {
        let sel = NSSelectorFromString("fetchRemindersMatchingTitle:dueAfter:dueBefore:isCompleted:hasLocation:location:error:")
        typealias FetchFunc = @convention(c) (AnyObject, Selector, NSString?, Any?, Any?, Any?, Any?, Any?, UnsafeMutablePointer<NSError?>) -> NSArray?
        let imp = unsafeBitCast(class_getMethodImplementation(type(of: store), sel)!, to: FetchFunc.self)

        var error: NSError?
        let titleArg = title.map { $0 as NSString }
        let completedArg = completedFilter.map { $0 as NSNumber }
        guard let results = imp(store, sel, titleArg, nil, nil, completedArg, nil, nil, &error) else {
            throw BridgeError.fetchFailed(error?.localizedDescription ?? "unknown error")
        }
        return results.compactMap { $0 as? NSObject }
    }

    func fetchLists() throws -> [NSObject] {
        let sel = NSSelectorFromString("fetchEligibleDefaultListsWithError:")
        typealias FetchFunc = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> NSArray?
        let imp = unsafeBitCast(class_getMethodImplementation(type(of: store), sel)!, to: FetchFunc.self)

        var error: NSError?
        guard let results = imp(store, sel, &error) else {
            throw BridgeError.fetchFailed(error?.localizedDescription ?? "unknown error")
        }
        return results.compactMap { $0 as? NSObject }
    }

    // MARK: - Save Request

    func createSaveRequest() -> NSObject {
        let sr = saveRequestClass.perform(NSSelectorFromString("alloc")).takeUnretainedValue() as! NSObject
        _ = sr.perform(NSSelectorFromString("initWithStore:"), with: store)
        return sr
    }

    func updateReminder(_ saveRequest: NSObject, reminder: NSObject) -> NSObject {
        return saveRequest.perform(NSSelectorFromString("updateReminder:"), with: reminder).takeUnretainedValue() as! NSObject
    }

    func save(_ saveRequest: NSObject) throws {
        let sel = NSSelectorFromString("saveSynchronouslyWithError:")
        typealias SaveFunc = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> Bool
        let imp = unsafeBitCast(class_getMethodImplementation(type(of: saveRequest), sel)!, to: SaveFunc.self)

        var error: NSError?
        let success = imp(saveRequest, sel, &error)
        if !success {
            throw BridgeError.saveFailed(error?.localizedDescription ?? "unknown error")
        }
    }

    // MARK: - List Helpers

    func fetchDefaultList() throws -> NSObject {
        let sel = NSSelectorFromString("fetchDefaultListWithError:")
        typealias FetchFunc = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> AnyObject?
        let imp = unsafeBitCast(class_getMethodImplementation(type(of: store), sel)!, to: FetchFunc.self)

        var error: NSError?
        guard let list = imp(store, sel, &error) as? NSObject else {
            throw BridgeError.fetchFailed("Could not get default list: \(error?.localizedDescription ?? "unknown")")
        }
        return list
    }

    // MARK: - Create Reminder

    func addReminder(_ saveRequest: NSObject, title: String, toList list: NSObject) -> NSObject {
        // Get a list change item first
        let listChangeItem = saveRequest.perform(NSSelectorFromString("updateList:"), with: list).takeUnretainedValue() as! NSObject
        // Add reminder to that list
        let changeItem = saveRequest.perform(
            NSSelectorFromString("addReminderWithTitle:toListChangeItem:"),
            with: title as NSString,
            with: listChangeItem
        ).takeUnretainedValue() as! NSObject
        return changeItem
    }

    // MARK: - Urgent Flag

    func isUrgent(_ reminder: NSObject) -> Bool {
        return (reminder.value(forKey: "isUrgentStateEnabledForCurrentUser") as? Bool) ?? false
    }

    func setUrgent(_ changeItem: NSObject, enabled: Bool) {
        let ctx = changeItem.value(forKey: "urgentAlarmContext") as! NSObject
        ctx.setValue(enabled, forKey: "isUrgentStateEnabledForCurrentUser")
    }

    // MARK: - Alarm Trigger

    func addAlarmTrigger(_ changeItem: NSObject, date: Date) {
        guard let triggerClass = alarmDateTriggerClass else {
            printErr("Warning: REMAlarmDateTrigger not found, skipping alarm trigger")
            return
        }

        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)

        let sel = NSSelectorFromString("addAlarmWithTrigger:")
        let triggerInitSel = NSSelectorFromString("triggerWithDateComponents:")

        // Try class method first
        if triggerClass.responds(to: triggerInitSel) {
            let trigger = triggerClass.perform(triggerInitSel, with: components).takeUnretainedValue()
            changeItem.perform(sel, with: trigger)
        } else {
            // Try alloc/init pattern
            let trigger = triggerClass.perform(NSSelectorFromString("alloc")).takeUnretainedValue() as! NSObject
            _ = trigger.perform(NSSelectorFromString("initWithDateComponents:"), with: components)
            changeItem.perform(sel, with: trigger)
        }
    }

    // MARK: - Due Date

    func setDueDate(_ changeItem: NSObject, date: Date) {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        changeItem.setValue(components, forKey: "dueDateComponents")
    }

    // MARK: - Reminder Properties

    func title(of reminder: NSObject) -> String {
        return (reminder.value(forKey: "titleAsString") as? String) ?? "(untitled)"
    }

    func dueDate(of reminder: NSObject) -> DateComponents? {
        return reminder.value(forKey: "dueDateComponents") as? DateComponents
    }

    func isCompleted(_ reminder: NSObject) -> Bool {
        return (reminder.value(forKey: "isCompleted") as? Bool) ?? false
    }

    func listTitle(of reminder: NSObject) -> String {
        if let list = reminder.value(forKey: "list") as? NSObject {
            return (list.value(forKey: "name") as? String) ?? "(unknown)"
        }
        return "(unknown)"
    }
}

enum BridgeError: Error, CustomStringConvertible {
    case frameworkNotFound(String)
    case classNotFound(String)
    case fetchFailed(String)
    case saveFailed(String)
    case reminderNotFound(String)

    var description: String {
        switch self {
        case .frameworkNotFound(let name): return "Could not load framework: \(name)"
        case .classNotFound(let name): return "Could not find class: \(name)"
        case .fetchFailed(let msg): return "Fetch failed: \(msg)"
        case .saveFailed(let msg): return "Save failed: \(msg)"
        case .reminderNotFound(let title): return "Reminder not found: \(title)"
        }
    }
}

// MARK: - Date Parsing

func parseDate(_ string: String) -> Date? {
    // Try ISO 8601 first
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]
    if let date = iso.date(from: string) { return date }

    // Try common formats
    let formats = [
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd h:mm a",
        "yyyy-MM-dd'T'HH:mm",
        "MM/dd/yyyy HH:mm",
        "MM/dd/yyyy h:mm a",
        "yyyy-MM-dd",
    ]
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    for fmt in formats {
        df.dateFormat = fmt
        if let date = df.date(from: string) { return date }
    }

    // Try natural language
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
    if let match = detector?.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
       let date = match.date {
        return date
    }

    return nil
}

func formatDate(_ components: DateComponents) -> String {
    let calendar = Calendar.current
    guard let date = calendar.date(from: components) else { return "(invalid date)" }
    let df = DateFormatter()
    df.dateStyle = .medium
    df.timeStyle = .short
    return df.string(from: date)
}

// MARK: - Output Helpers

func printErr(_ msg: String) {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
}

// MARK: - Commands

func cmdList(bridge: ReminderKitBridge, listFilter: String?) throws {
    var reminders = try bridge.fetchReminders(completedFilter: false)

    if let filter = listFilter {
        reminders = reminders.filter { bridge.listTitle(of: $0).lowercased() == filter.lowercased() }
    }

    if reminders.isEmpty {
        print("No incomplete reminders found.")
        return
    }

    // Sort: urgent first, then by title
    reminders.sort { a, b in
        let ua = bridge.isUrgent(a)
        let ub = bridge.isUrgent(b)
        if ua != ub { return ua }
        return bridge.title(of: a) < bridge.title(of: b)
    }

    let maxTitle = max(reminders.map { bridge.title(of: $0).count }.max() ?? 5, 5)
    let maxList = max(reminders.map { bridge.listTitle(of: $0).count }.max() ?? 4, 4)

    func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }

    print("\(pad("URGENT", 8))\(pad("TITLE", maxTitle + 2))\(pad("LIST", maxList + 2))DUE")
    print(String(repeating: "─", count: maxTitle + maxList + 30))

    for r in reminders {
        let urgent = bridge.isUrgent(r) ? "  ◉   " : "  ○   "
        let title = pad(bridge.title(of: r), maxTitle + 2)
        let list = pad(bridge.listTitle(of: r), maxList + 2)
        let due = bridge.dueDate(of: r).map { formatDate($0) } ?? "—"
        print("\(urgent)\(title)\(list)\(due)")
    }

    let urgentCount = reminders.filter { bridge.isUrgent($0) }.count
    print("\n\(reminders.count) reminder(s), \(urgentCount) urgent")
}

func cmdGet(bridge: ReminderKitBridge, title: String) throws {
    let reminders = try bridge.fetchReminders(title: title)
    guard let reminder = reminders.first else {
        throw BridgeError.reminderNotFound(title)
    }

    print("Title:    \(bridge.title(of: reminder))")
    print("List:     \(bridge.listTitle(of: reminder))")
    print("Urgent:   \(bridge.isUrgent(reminder) ? "YES ◉" : "NO ○")")
    print("Complete: \(bridge.isCompleted(reminder) ? "YES" : "NO")")
    if let due = bridge.dueDate(of: reminder) {
        print("Due:      \(formatDate(due))")
    } else {
        print("Due:      —")
    }
}

func cmdToggle(bridge: ReminderKitBridge, title: String, forceState: Bool?) throws {
    let reminders = try bridge.fetchReminders(title: title)
    guard let reminder = reminders.first else {
        throw BridgeError.reminderNotFound(title)
    }

    let currentState = bridge.isUrgent(reminder)
    let newState = forceState ?? !currentState

    if currentState == newState {
        print("\"\(bridge.title(of: reminder))\" is already \(newState ? "urgent" : "not urgent"). No change needed.")
        return
    }

    let saveRequest = bridge.createSaveRequest()
    let changeItem = bridge.updateReminder(saveRequest, reminder: reminder)
    bridge.setUrgent(changeItem, enabled: newState)
    try bridge.save(saveRequest)

    print("\"\(bridge.title(of: reminder))\" → \(newState ? "URGENT ◉" : "not urgent ○")")
}

func cmdCreate(bridge: ReminderKitBridge, title: String, dateStr: String?, urgent: Bool, listName: String?) throws {
    // Deduplication: check if a reminder with the same title and due date already exists
    if let dateStr = dateStr, let targetDate = parseDate(dateStr) {
        let existing = try bridge.fetchReminders(title: title)
        let calendar = Calendar.current
        let targetComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: targetDate)

        for r in existing {
            if let due = bridge.dueDate(of: r) {
                if due.year == targetComponents.year &&
                   due.month == targetComponents.month &&
                   due.day == targetComponents.day &&
                   due.hour == targetComponents.hour &&
                   due.minute == targetComponents.minute {
                    print("Skipped: \"\(title)\" already exists for \(DateFormatter.localizedString(from: targetDate, dateStyle: .medium, timeStyle: .short))")
                    return
                }
            }
        }
    }

    // Find target list
    var targetList: NSObject
    if let listName = listName {
        let lists = try bridge.fetchLists()
        if let found = lists.first(where: { ($0.value(forKey: "name") as? String)?.lowercased() == listName.lowercased() }) {
            targetList = found
        } else {
            printErr("Warning: List \"\(listName)\" not found. Using default list.")
            targetList = try bridge.fetchDefaultList()
        }
    } else {
        targetList = try bridge.fetchDefaultList()
    }

    let saveRequest = bridge.createSaveRequest()
    let changeItem = bridge.addReminder(saveRequest, title: title, toList: targetList)

    // Set due date and alarm trigger
    if let dateStr = dateStr, let date = parseDate(dateStr) {
        bridge.setDueDate(changeItem, date: date)
        bridge.addAlarmTrigger(changeItem, date: date)
    } else if dateStr != nil {
        printErr("Warning: Could not parse date. Creating reminder without due date.")
    }

    // Set urgent flag
    if urgent {
        bridge.setUrgent(changeItem, enabled: true)
    }

    try bridge.save(saveRequest)

    let urgentLabel = urgent ? " [URGENT ◉]" : ""
    let dateLabel = dateStr.flatMap(parseDate).map { " due \(DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short))" } ?? ""
    print("Created: \"\(title)\"\(urgentLabel)\(dateLabel)")
}

// MARK: - Usage

func printUsage() {
    let usage = """
    urgent-reminder — manage Apple Reminders with urgent alarm support

    USAGE:
      urgent-reminder list [--list <name>]
      urgent-reminder get <title>
      urgent-reminder create <title> --date <date> [--urgent] [--list <name>]
      urgent-reminder toggle <title> [--on | --off]

    COMMANDS:
      list      List all incomplete reminders with urgent state
      get       Show details for a specific reminder
      create    Create a new reminder (optionally urgent)
      toggle    Toggle the urgent flag on an existing reminder

    OPTIONS:
      --list <name>   Filter by or assign to a specific reminder list
      --date <date>   Due date (e.g. "2026-02-15 9:00 AM", "2026-02-15T09:00")
      --urgent        Mark the new reminder as urgent (bypasses Focus/DND)
      --on / --off    Force urgent state on or off (for toggle command)

    EXAMPLES:
      urgent-reminder list
      urgent-reminder list --list Work
      urgent-reminder get "Buy groceries"
      urgent-reminder create "Wake up!" --date "2026-02-10 7:00 AM" --urgent
      urgent-reminder create "Meeting prep" --date "2026-02-10 9:00 AM" --list Work
      urgent-reminder toggle "Buy groceries" --on
      urgent-reminder toggle "Wake up!" --off

    NOTE: Uses Apple's private ReminderKit framework. Requires macOS 26.2+.
    """
    print(usage)
}

// MARK: - Argument Parsing

struct ParsedArgs {
    let command: String
    var positional: [String] = []
    var flags: Set<String> = []
    var options: [String: String] = [:]
}

func parseArgs(_ args: [String]) -> ParsedArgs? {
    guard args.count > 1 else { return nil }

    var parsed = ParsedArgs(command: args[1].lowercased())
    var i = 2
    while i < args.count {
        let arg = args[i]
        if arg.hasPrefix("--") {
            let flag = String(arg.dropFirst(2)).lowercased()
            // Check if next arg is a value (not another flag)
            if i + 1 < args.count && !args[i + 1].hasPrefix("--") &&
               ["list", "date"].contains(flag) {
                parsed.options[flag] = args[i + 1]
                i += 2
            } else {
                parsed.flags.insert(flag)
                i += 1
            }
        } else {
            parsed.positional.append(arg)
            i += 1
        }
    }
    return parsed
}

// MARK: - Main

func main() {
    guard let args = parseArgs(CommandLine.arguments) else {
        printUsage()
        exit(0)
    }

    do {
        let bridge = try ReminderKitBridge()

        switch args.command {
        case "list":
            try cmdList(bridge: bridge, listFilter: args.options["list"])

        case "get":
            guard let title = args.positional.first else {
                printErr("Error: 'get' requires a reminder title.")
                printUsage()
                exit(1)
            }
            try cmdGet(bridge: bridge, title: title)

        case "create":
            guard let title = args.positional.first else {
                printErr("Error: 'create' requires a reminder title.")
                printUsage()
                exit(1)
            }
            let isUrgent = args.flags.contains("urgent")
            try cmdCreate(
                bridge: bridge,
                title: title,
                dateStr: args.options["date"],
                urgent: isUrgent,
                listName: args.options["list"]
            )

        case "toggle":
            guard let title = args.positional.first else {
                printErr("Error: 'toggle' requires a reminder title.")
                printUsage()
                exit(1)
            }
            var forceState: Bool? = nil
            if args.flags.contains("on") { forceState = true }
            if args.flags.contains("off") { forceState = false }
            try cmdToggle(bridge: bridge, title: title, forceState: forceState)

        case "help", "-h", "--help":
            printUsage()

        default:
            printErr("Unknown command: \(args.command)")
            printUsage()
            exit(1)
        }
    } catch {
        printErr("Error: \(error)")
        exit(1)
    }
}

main()
