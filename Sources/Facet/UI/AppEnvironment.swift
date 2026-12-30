import Foundation
import FacetCore

/// Centralizes Production vs. Staging storage paths and UserDefaults suites
/// so no subsystem accidentally writes staging state into production stores.
struct AppEnvironment {
    let isStaging: Bool
    let defaults: UserDefaults
    let appSupportDirectory: URL
    let notesDirectory: URL

    var batteryHistoryURL: URL {
        appSupportDirectory.appendingPathComponent(isStaging ? "battery-staging.json" : "battery.json")
    }

    var clipboardHistoryURL: URL {
        appSupportDirectory.appendingPathComponent(isStaging ? "clipboard-staging.json" : "clipboard.json")
    }

    var frecencyURL: URL {
        appSupportDirectory.appendingPathComponent(isStaging ? "frecency-staging.json" : "frecency.json")
    }

    var notesFileURL: URL {
        notesDirectory.appendingPathComponent("notes.json")
    }

    var notesBoardWindowAutosaveName: String {
        isStaging ? "FacetNotesBoardWindowV2Staging" : "FacetNotesBoardWindowV2"
    }

    static func current() -> AppEnvironment {
        let staging = (Bundle.main.bundleIdentifier?.hasSuffix(".staging") == true)
            || CommandLine.arguments.contains("--staging")

        let defaults: UserDefaults
        if staging, let stagingSuite = UserDefaults(suiteName: "dev.tndd.Facet.staging") {
            defaults = stagingSuite
        } else {
            defaults = .standard
        }

        let appSupportRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appSupport = appSupportRoot.appendingPathComponent("Facet", isDirectory: true)
        let notesDir = appSupportRoot.appendingPathComponent(staging ? "Facet-Staging" : "Facet", isDirectory: true)

        return AppEnvironment(
            isStaging: staging,
            defaults: defaults,
            appSupportDirectory: appSupport,
            notesDirectory: notesDir
        )
    }

    func loadInitialConfig() -> AppConfig {
        // On first staging launch, seed from production config (strictly read-only) so the user previews their real bindings.
        if isStaging, defaults.data(forKey: "facet.appConfig.v1") == nil,
           let prodSuite = UserDefaults(suiteName: "dev.tndd.Facet") {
            return ConfigStore.load(from: prodSuite, recoverOnFailure: false)
        }
        return ConfigStore.load(from: defaults)
    }
}
