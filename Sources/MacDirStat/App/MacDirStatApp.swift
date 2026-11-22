import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        // Command-line modes, handy for checking numbers without the UI:
        //   MacDirStat --scan <folder> [--engine posix] [--save [--db file]]
        //   MacDirStat --history [folder] [--db file]   saved snapshots
        //   MacDirStat --compare <folder> [--db file] [--png out.png] [--save]   changes since the last snapshot
        //   MacDirStat --bench <folder>
        //   MacDirStat --disk [folder] [--png out.png]   disk bar numbers (optionally with a scan placed in it)
        //   MacDirStat --render <folder> <output.png> [--measure onDisk|reclaimable|logical] [--color type|age|lastUsed]
        //   MacDirStat --untouched <folder> [--min bytes] [--months n]   big items nothing has used lately
        //   MacDirStat --known <folder> [--min bytes]   items the built-in guide recognizes
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count && !args[$0 + 1].hasPrefix("--") ? args[$0 + 1] : nil }
        }
        let database = value(after: "--db").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? HistoryStore.defaultLocation
        if let i = args.firstIndex(of: "--scan"), i + 1 < args.count {
            CLI.scan(args[i + 1], engine: value(after: "--engine") ?? "fast",
                     saveTo: args.contains("--save") ? database : nil)
            exit(0)
        }
        if let folder = value(after: "--known") {
            CLI.known(folder, minimumBytes: Int64(value(after: "--min") ?? "") ?? 50_000_000)
            exit(0)
        }
        if let folder = value(after: "--untouched") {
            CLI.untouched(folder, minimumBytes: Int64(value(after: "--min") ?? "") ?? 500_000_000,
                          months: Int(value(after: "--months") ?? "") ?? 6)
            exit(0)
        }
        if let folder = value(after: "--compare") {
            MainActor.assumeIsolated {
                CLI.compare(folder, database: database, png: value(after: "--png"), save: args.contains("--save"))
            }
            exit(0)
        }
        if args.contains("--history") {
            CLI.history(value(after: "--history"), database: database)
            exit(0)
        }
        if let i = args.firstIndex(of: "--disk") {
            let folder = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : nil
            let output = args.firstIndex(of: "--png").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            CLI.disk(scanning: folder, renderOutput: output)
            exit(0)
        }
        if let i = args.firstIndex(of: "--bench"), i + 1 < args.count {
            CLI.bench(args[i + 1])
            exit(0)
        }
        if let i = args.firstIndex(of: "--render"), i + 2 < args.count {
            let measure = args.firstIndex(of: "--measure").flatMap { $0 + 1 < args.count ? SizeMeasure(rawValue: args[$0 + 1]) : nil }
            let color = args.firstIndex(of: "--color").flatMap { $0 + 1 < args.count ? ColorMode(rawValue: args[$0 + 1]) : nil }
            MainActor.assumeIsolated {
                CLI.render(args[i + 1], to: args[i + 2], measure: measure ?? .reclaimable, color: color ?? .type,
                           flat: args.contains("--flat"))
            }
            exit(0)
        }
        MacDirStatApp.main()
    }
}

struct MacDirStatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("MacDirStat", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r")
                    .disabled(model.scannedURL == nil || model.isScanning)
            }
            CommandGroup(after: .pasteboard) {
                Button(model.selectedNodes.count > 1 ? "Move \(model.selectedNodes.count) Items to Trash…" : "Move to Trash…") {
                    model.requestTrash(model.selectedNodes)
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.selectedNodes.isEmpty || model.isCleaning)
                Divider()
                Button("Quick Look") { model.toggleQuickLook() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(model.selection == nil && model.quickLookURL == nil)
                Button("Open") { if let node = model.selection { model.open(file: node) } }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                    .disabled(model.selection == nil)
            }
            CommandGroup(after: .toolbar) {
                Toggle("Cushion Shading", isOn: $model.cushionShading)
                    .keyboardShortcut("c", modifiers: [.command, .option])
            }
            CommandMenu("Go") {
                Button("Enclosing Folder") { model.zoomOut() }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(model.zoomRoot?.parent == nil)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (swift run) rather than a .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
