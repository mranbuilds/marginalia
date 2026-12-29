import AppKit

enum ServicesRepair {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static let pbs = "/System/Library/CoreServices/pbs"

    @discardableResult
    static func run(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return "could not run: \(error.localizedDescription)"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func runAtLaunch() {
        let me = Bundle.main.bundleURL.standardizedFileURL
        guard me.path.hasPrefix("/Applications/"), let id = Bundle.main.bundleIdentifier else {
            Log.write("Right-click menu: left as it is, because this copy does not run from Applications")
            return
        }
        DispatchQueue.global(qos: .utility).async {
            var removed: [String] = []
            for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id) where url.standardizedFileURL != me {
                run(lsregister, ["-u", url.path])
                removed.append(url.path)
            }
            run(lsregister, ["-f", me.path])
            run(pbs, ["-flush"])
            run(pbs, ["-update"])
            let dump = run(pbs, ["-dump_pboard"])
            let registered = dump.contains("Ask Marginalia") ? "yes" : (dump.count < 300 ? "could not check" : "no")
            let line = "Right-click menu refreshed; other copies unregistered: \(removed.isEmpty ? "none" : removed.joined(separator: ", ")); Ask Marginalia listed: \(registered)"
            DispatchQueue.main.async {
                NSUpdateDynamicServices()
                Log.write(line)
            }
        }
    }
}
