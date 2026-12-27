#!/usr/bin/env swift
// Inspect an existing Catalyst product without opening it or changing its signature.
import Foundation
import Security

typealias Plist = [String: Any]

struct Issue: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Issue(message) }
}

func plist(at url: URL) throws -> Plist {
    let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
    guard let dictionary = value as? Plist else { throw Issue("Invalid plist at \(url.path)") }
    return dictionary
}

func checkAPIReasons(in contents: URL) throws {
    let file = contents.appendingPathComponent("Resources/PrivacyInfo.xcprivacy")
    let manifest = try plist(at: file)
    let uses = manifest["NSPrivacyAccessedAPITypes"] as? [Plist] ?? []
    let required = ["UserDefaults": ["CA92.1", "1C8F.1"],
                    "SystemBootTime": ["35F9.1"], "FileTimestamp": ["C617.1"]]
    for (name, reasons) in required {
        let entries = uses.filter { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategory" + name }
        let declared = entries.first?["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? []
        try require(entries.count == 1 && Set(declared).isSuperset(of: reasons),
                    "Check \(name) reasons in \(file.path)")
    }
}

/// A resource present in the source catalog can still be missing from one target.
/// Read each language's own table so fallback to English cannot hide that loss.
struct Catalog {
    struct Tables {
        var values: [String: String] = [:]
        var plurals: Set<String> = []
    }
    private var languages: [String: Tables] = [:]

    init(_ url: URL) throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let entries = (json as? Plist)?["strings"] as? [String: Plist] else {
            throw Issue("Expected an Xcode string catalog at \(url.path)")
        }
        for (key, entry) in entries {
            guard entry["extractionState"] as? String != "stale", entry["shouldTranslate"] as? Bool != false,
                  let translations = entry["localizations"] as? [String: Plist] else { continue }
            for (language, translation) in translations {
                // Xcode expands substitutions into positional format strings.
                // Only literal translations can be compared directly.
                if translation["substitutions"] != nil || (translation["variations"] as? Plist)?["plural"] != nil {
                    languages[language, default: Tables()].plurals.insert(key)
                } else if let unit = translation["stringUnit"] as? Plist,
                          unit["state"] as? String == "translated", let value = unit["value"] as? String {
                    languages[language, default: Tables()].values[key] = value
                }
            }
        }
        try require(!languages.isEmpty, "No translations found in \(url.path)")
    }

    func check(_ contents: URL, id: String) throws {
        let resources = contents.appendingPathComponent("Resources")
        let folders = try FileManager.default.contentsOfDirectory(atPath: resources.path)
        for (language, tables) in languages.sorted(by: { $0.key < $1.key }) {
            let folder = language + ".lproj"
            try require(folders.contains(folder), "Missing \(folder) in \(id)")
            let path = resources.appendingPathComponent(folder)
            if !tables.values.isEmpty {
                let strings = try plist(at: path.appendingPathComponent("Localizable.strings"))
                for (key, value) in tables.values.sorted(by: { $0.key < $1.key }) {
                    try require(strings[key] as? String == value, "Check \(language) translation of \(key) in \(id)")
                }
            }
            if !tables.plurals.isEmpty {
                let plurals = try plist(at: path.appendingPathComponent("Localizable.stringsdict"))
                for key in tables.plurals.sorted() {
                    let format = (plurals[key] as? Plist)?["NSStringLocalizedFormatKey"] as? String
                    try require(format?.isEmpty == false, "Missing \(language) plural for \(key) in \(id)")
                }
            }
        }
    }
}

enum Signing: String {
    case build, development, distribution
}

/// Use the Security framework's entitlement dictionary, including when
/// the signature has only a DER representation. Never print its values.
func signingInfo(_ bundle: URL, id: String, appID: String, signing: Signing) throws -> String? {
    if signing == .build { return nil }
    var code: SecStaticCode?
    let read = SecStaticCodeCreateWithPath(bundle as CFURL, [], &code)
    guard read == errSecSuccess, let code else { throw Issue("Cannot read \(id) signature (\(read))") }
    let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
    let status = SecStaticCodeCheckValidity(code, flags, nil)
    try require(status == errSecSuccess, "Invalid \(id) signature (\(status))")
    var metadata: CFDictionary?
    let copied = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &metadata)
    guard copied == errSecSuccess, let info = metadata as? Plist,
          info[kSecCodeInfoIdentifier as String] as? String == id,
          let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
          let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? Plist else {
        throw Issue("Missing signing team, identifier or entitlements for \(id)")
    }
    for key in ["com.apple.security.app-sandbox", "com.apple.security.network.client"] {
        try require(entitlements[key] as? Bool == true, "Expected \(key) on \(id)")
    }
    let groups = entitlements["com.apple.security.application-groups"] as? [String]
    try require(groups == ["group." + appID], "Unexpected app group for \(id)")
    if signing == .distribution {
        for key in ["com.apple.security.get-task-allow", "get-task-allow"] {
            try require(entitlements[key] as? Bool != true, "Debugging is enabled on \(id)")
        }
    }
    if id == appID {
        let expected = signing == .distribution ? "production" : "development"
        try require(entitlements["com.apple.developer.aps-environment"] as? String == expected,
                    "Check the Mac push environment for \(id)")
        if let mobile = entitlements["aps-environment"] {
            try require(mobile as? String == expected, "Mismatched push environments for \(id)")
        }
    }
    return team
}

func check(_ app: URL, beta: Bool, signing: Signing, catalog: Catalog?) throws {
    let id = "com.honganhkhoa.Surround" + (beta ? ".Beta" : "")
    let scheme = beta ? "surround-beta" : "surround"
    let plugins = app.appendingPathComponent("Contents/PlugIns")
    let extensions = try FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "appex" }
    guard extensions.count == 1, let widget = extensions.first else {
        throw Issue("The Mac app must embed just the widget extension")
    }

    func inspect(_ url: URL, _ bundleID: String) throws -> (Plist, String?) {
        let contents = url.appendingPathComponent("Contents")
        let info = try plist(at: contents.appendingPathComponent("Info.plist"))
        try require(info["CFBundleIdentifier"] as? String == bundleID, "Wrong identifier for \(url.lastPathComponent)")
        try require(info["CFBundleSupportedPlatforms"] as? [String] == ["MacOSX"]
                    && info["LSMinimumSystemVersion"] as? String == "26.0", "Check Mac platform and minimum on \(bundleID)")
        try checkAPIReasons(in: contents)
        try catalog?.check(contents, id: bundleID)
        return (info, try signingInfo(url, id: bundleID, appID: id, signing: signing))
    }
    let (main, mainTeam) = try inspect(app, id)
    let (child, childTeam) = try inspect(widget, id + ".SurroundWidgets")
    try require(mainTeam == childTeam, "App and extension signing teams differ")
    for key in ["CFBundleVersion", "CFBundleShortVersionString"] {
        let value = main[key] as? String
        try require(value?.isEmpty == false && value == child[key] as? String, "Mismatched or missing \(key)")
    }
    let kinds = main["CFBundleURLTypes"] as? [Plist] ?? []
    let schemes = kinds.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    try require(schemes == [scheme], "Check URL scheme for \(id)")
    let scenes = main["UIApplicationSceneManifest"] as? Plist
    try require(scenes?["UIApplicationSupportsMultipleScenes"] as? Bool == true, "Multiple windows are disabled")
    let ext = child["NSExtension"] as? Plist
    try require(ext?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension",
                "Expected WidgetKit extension")
    print("\(id) and widget passed Catalyst bundle checks (\(signing.rawValue))")
}

let args = CommandLine.arguments
guard (4...5).contains(args.count), ["production", "beta"].contains(args[1]), let signing = Signing(rawValue: args[2]) else {
    print("Usage: xcrun swift validate-catalyst-bundle.swift production|beta build|development|distribution path/to/Surround.app [path/to/Localizable.xcstrings]")
    exit(2)
}
do {
    let catalog = args.count == 5 ? try Catalog(URL(fileURLWithPath: args[4])) : nil
    try check(URL(fileURLWithPath: args[3]), beta: args[1] == "beta", signing: signing, catalog: catalog)
} catch {
    print("Catalyst bundle check failed — \(error)")
    exit(1)
}
