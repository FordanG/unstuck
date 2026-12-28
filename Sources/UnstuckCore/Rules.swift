import Foundation

/// What each kind of process is, and which ones the app must never touch.
public enum Rules {
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]
    static let renderers: Set<String> = ["blender", "ffmpeg", "ffprobe", "handbrakecli", "aerender", "melt"]
    static let tools: Set<String> = ["node", "deno", "bun", "ruby", "perl", "java", "php", "rclone", "rsync", "esbuild",
                                     "xcodebuild", "swift-frontend", "tsx", "wget", "curl", "yt-dlp", "magick", "sox", "whisper", "whisper-cli"]

    static let transfers: Set<String> = ["rclone", "rsync", "curl", "wget", "yt-dlp"]

    static func isPython(_ n: String) -> Bool { n.lowercased().hasPrefix("python") }
    static func isShell(_ p: Proc) -> Bool { shells.contains(p.name) }

    /// A headless render. Blender with its window open is a normal app, not a job.
    static func isRenderer(_ p: Proc) -> Bool {
        let n = p.name.lowercased()
        guard renderers.contains(n) else { return false }
        return n != "blender" || p.args.contains("-b") || p.args.contains("--background")
    }

    /// Command-line programs started by scripts, terminals or coding agents.
    static func isJob(_ p: Proc) -> Bool {
        let n = p.name.lowercased()
        if n == "blender" { return isRenderer(p) }
        if n == "codex" { return p.args.contains("exec") }
        if isPython(n) || shells.contains(n) || renderers.contains(n) || tools.contains(n) { return !isInsideApp(p) }
        return false
    }

    /// Helpers that ship inside an app belong to that app. Xcode's own Python and Blender are exceptions.
    static func isInsideApp(_ p: Proc) -> Bool {
        guard p.path.contains(".app/Contents/") else { return false }
        if p.path.contains("/Xcode.app/Contents/Developer/") || p.name == "Blender" { return false }
        return !(isPython(p.name) && p.path.contains("/Python.app/Contents/MacOS/"))
    }

    static func wantsArguments(_ p: Proc) -> Bool {
        let n = p.name.lowercased()
        return isPython(n) || shells.contains(n) || renderers.contains(n) || tools.contains(n) || n == "codex" || n == "launchd_sim"
    }

    static func isSimulator(_ p: Proc) -> Bool {
        p.name == "launchd_sim" || p.path.contains("/CoreSimulator/") || p.path.contains(".simruntime/")
    }

    static func isNode(_ p: Proc) -> Bool { ["node", "bun", "deno"].contains(p.name.lowercased()) && !isInsideApp(p) }
    /// MCP and language servers wait quietly for the app that started them.
    static func isToolServer(_ p: Proc) -> Bool {
        p.args.contains { a in let l = a.lowercased(); return l.contains("mcp") || l.contains("--stdio") || l.contains("language-server") || l.contains("langserver") || l.contains("tsserver") }
    }

    /// Commands can contain passwords and tokens, which should not appear on screen.
    static func hideSecrets(_ args: [String]) -> [String] {
        var out: [String] = [], hideNext = false
        for a in args {
            let l = a.lowercased(), sensitive = ["token", "secret", "password", "passwd", "api-key", "api_key", "apikey", "authorization", "bearer"].contains { l.contains($0) }
            if hideNext { out.append("•••"); hideNext = l == "bearer" || l.hasSuffix("authorization:"); continue }
            guard sensitive else { out.append(a); continue }
            if let r = a.range(of: "bearer ", options: .caseInsensitive) { out.append(a[..<r.upperBound] + "•••") }
            else if let i = a.firstIndex(where: { $0 == "=" || $0 == ":" }), a.index(after: i) < a.endIndex { out.append(a[...i] + "•••") }
            else { out.append(a); hideNext = a.hasPrefix("-") || l == "bearer" || l.hasSuffix("authorization:") }
        }
        return out
    }

    /// Processes that must never be signalled, whatever the list says. `claude` is only set when someone chose to stop a Claude session.
    public static func isProtected(_ p: Proc, me: UInt32 = getuid(), own: Int32 = getpid(), claude: Bool = false) -> Bool {
        if p.pid <= 1 || p.pid == own || p.uid != me { return true }
        if !claude, p.name.lowercased() == "claude" || p.name.hasPrefix("Claude") { return true }
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { p.path.hasPrefix($0) }
    }

    /// Script or command a person would recognise, such as "render.py".
    static func title(_ p: Proc) -> String {
        let n = p.name.lowercased(), a = Array(p.args.dropFirst())
        if isRenderer(p) {
            if let i = a.firstIndex(where: { $0 == "-P" || $0 == "--python" }), i + 1 < a.count { return "Blender · " + last(a[i + 1]) }
            return p.name
        }
        if a.contains(where: { $0.contains("multiprocessing") }) { return "Python worker" }
        if n == "codex" { return "Codex job" }
        guard isPython(n) || shells.contains(n) || ["node", "deno", "bun", "ruby", "perl", "php", "tsx"].contains(n) else { return p.name }
        let takesValue: Set<String> = ["--require", "-r", "--import", "--loader", "-W", "-X", "--env-file"]
        var i = 0
        while i < a.count {
            if a[i] == "-m", i + 1 < a.count { return a[i + 1] }
            if a[i] == "-c" || a[i] == "-e" || a[i] == "-lc" { return shells.contains(n) ? "Shell command" : "\(kind(p)) snippet" }
            if takesValue.contains(a[i]) { i += 2; continue }
            if !a[i].hasPrefix("-") { return last(a[i]) }
            i += 1
        }
        return kind(p)
    }

    static func kind(_ p: Proc) -> String {
        let n = p.name.lowercased()
        if isPython(n) { return "Python" }
        if shells.contains(n) { return "Shell" }
        return ["node": "Node", "ruby": "Ruby", "java": "Java", "php": "PHP", "perl": "Perl"][n] ?? p.name
    }

    /// Folder name to show, with temporary Claude folders named as such.
    static func place(_ folder: String?) -> String? {
        guard let f = folder, f != "/" else { return nil }
        let home = NSHomeDirectory()
        if f == home { return nil }
        if f.hasPrefix("/private/tmp/claude") || f.contains("/scratch-workspaces/") { return last(f) + " (temporary copy)" }
        if f.hasPrefix(home + "/Projects/") { return String(f.dropFirst((home + "/Projects/").count).split(separator: "/").first ?? "") }
        return last(f)
    }

    private static func last(_ s: String) -> String { (s as NSString).lastPathComponent }
}
