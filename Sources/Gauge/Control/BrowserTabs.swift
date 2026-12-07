import Foundation

struct BrowserTab: Identifiable, Hashable {
    let windowID: String
    let tabRef: String   // tab id (Chromium) or index (Safari)
    let title: String
    let url: String
    let isActive: Bool
    var id: String { "\(windowID):\(tabRef)" }
    var host: String { URL(string: url)?.host ?? url }
}

enum TabError: LocalizedError {
    case script(String)
    var errorDescription: String? {
        switch self {
        case .script(let message):
            if message.contains("-1743") || message.contains("Not authorized") {
                return "Gauge isn't allowed to control this browser. Enable it in System Settings › Privacy & Security › Automation."
            }
            return message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Lists and closes browser tabs/windows over Apple Events.
///
/// Chromium doesn't expose which renderer process hosts which tab, so the per-process view
/// shows renderers by resource use (killing one crashes the tabs it hosts), and this
/// view lists tabs by title so you can close the one you mean.
enum BrowserTabs {
    private static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium", "com.operasoftware.Opera"
    ]
    private static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    static func supports(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return chromium.contains(bundleID) || safari.contains(bundleID)
    }

    private static let separator = "\u{1F}"

    static func tabs(bundleID: String) async throws -> [BrowserTab] {
        let isSafari = safari.contains(bundleID)
        let tabID = isSafari ? "t" : "(id of tb)"
        let active = isSafari ? "(tb = current tab of w)" : "((id of tb) = (id of active tab of w))"
        let title = isSafari ? "(name of tb)" : "(title of tb)"
        let script = """
        set sep to ASCII character 31
        set out to ""
        tell application id "\(bundleID)"
            repeat with w in windows
                set wid to id of w
                set tabCount to count of tabs of w
                repeat with t from 1 to tabCount
                    set tb to tab t of w
                    set out to out & wid & sep & \(tabID) & sep & \(active) & sep & \(title) & sep & (URL of tb) & linefeed
                end repeat
            end repeat
        end tell
        return out
        """
        let output = try await run(script)
        return output.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: separator)
            guard parts.count >= 5 else { return nil }
            return BrowserTab(windowID: parts[0], tabRef: parts[1], title: parts[3].isEmpty ? "Untitled" : parts[3],
                              url: parts[4], isActive: parts[2] == "true")
        }
    }

    static func close(_ tab: BrowserTab, bundleID: String) async throws {
        let reference = safari.contains(bundleID)
            ? "tab \(tab.tabRef) of window id \(tab.windowID)"
            : "tab id \(tab.tabRef) of window id \(tab.windowID)"
        _ = try await run("tell application id \"\(bundleID)\" to close \(reference)")
    }

    static func closeWindow(_ windowID: String, bundleID: String) async throws {
        _ = try await run("tell application id \"\(bundleID)\" to close window id \(windowID)")
    }

    static func focus(_ tab: BrowserTab, bundleID: String) async throws {
        let script: String
        if safari.contains(bundleID) {
            script = """
            tell application id "\(bundleID)"
                set current tab of window id \(tab.windowID) to tab \(tab.tabRef) of window id \(tab.windowID)
                set index of window id \(tab.windowID) to 1
                activate
            end tell
            """
        } else {
            script = """
            tell application id "\(bundleID)"
                set w to window id \(tab.windowID)
                set i to 1
                repeat with tb in tabs of w
                    if id of tb is \(tab.tabRef) then exit repeat
                    set i to i + 1
                end repeat
                set active tab index of w to i
                set index of w to 1
                activate
            end tell
            """
        }
        _ = try await run(script)
    }

    private static func run(_ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let errorData = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: String(decoding: data, as: UTF8.self))
                } else {
                    continuation.resume(throwing: TabError.script(String(decoding: errorData, as: UTF8.self)))
                }
            }
        }
    }
}
