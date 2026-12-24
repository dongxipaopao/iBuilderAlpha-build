import Foundation
import ImageIO
import CoreText
import UniformTypeIdentifiers

/// "Exporter en IPA" (docs/EXPORT-LIVECONTAINER.md): the Swift side of `ibuilder_export_*`.
///
/// The work is the Rust crate's (`ibuilder-export`): the layout, the zip, the signatures.  This file owns what only the app
/// knows: which game is exportable, the cover as two PNGs, the free space, the signer (`gameapp_sign`: zsign and the .p12 of
/// the Keychain, which the Rust side never sees), the full image of a DirectArchive game, and the progress the sheet shows.
struct ExportEntitlements: Equatable {
    var increasedMemory: Bool = true
    var extendedVirtualAddressing: Bool = false
    var debuggingMemory: Bool = false

    var flagBits: UInt32 {
        var f = UInt32(IBUILDER_EXPORT_CUSTOM_ENTITLEMENTS)
        if increasedMemory { f |= UInt32(IBUILDER_EXPORT_ENT_INCREASED_MEM) }
        if extendedVirtualAddressing { f |= UInt32(IBUILDER_EXPORT_ENT_EXTENDED_VA) }
        if debuggingMemory { f |= UInt32(IBUILDER_EXPORT_ENT_DEBUG_MEM) }
        return f
    }

    /// What the sheet starts with: the extended address space is on when this app was given it. A game built with it (Ocarina of Time) stops at its start in an app without.
    static var ofThisApp: ExportEntitlements {
        var info = ibuilder_address_space()
        let file = ibuilder_address_space_info(&info) == 0 ? info.extended : -1
        return ExportEntitlements(extendedVirtualAddressing: SigningInspector.current.extendedAddressing(file: file) == true)
    }
}

struct ExportPlanInfo: Equatable {
    var ipa = ""
    var bundleId = ""
    var app: Int64 = 0
    var game: Int64 = 0
    var shaders: Int64 = 0
    var romfs: Int64 = 0
    var total: Int64 = 0
    var needed: Int64 = 0
    var files = 0
    /// The IPA's size with the shader library and without it (the plan weighs both ways, whatever the export is asked for)
    var totalWithShaders: Int64 = 0
    var totalWithoutShaders: Int64 = 0
    /// `full`, `descriptor1` (a .nup: DMSRC001), `descriptor2` (a .nsp/.xci: DMSRC002)
    var romfsKind = ""
    /// What the game's files weigh as a full image (the apparent length of RomFS.img)
    var romfsImageLen: Int64 = 0
    /// the bytes of the add-ons written whole when the game's full image is made (a .nsp/.xci game with prod.keys loaded)
    var aocFullBytes: Int64 = 0
    var containers: [String] = []
    var warnings: [String] = []
    /// A shader library made with « Essentiels » and not finished; how many shaders it holds, and the game's (both 0: the library does not say)
    var shadersPartial = false
    /// The IPA carries the shader translator: what the library lacks is translated during the game.
    var translates = false
    var shadersBuilt = 0
    var shadersInGame = 0
    /// What the Miis and system archives of `Documents/system` weigh (0: the app has none)
    var systemBytes: Int64 = 0

    init() {}

    init(parsing text: String) {
        for line in text.split(separator: "\n") {
            if line.hasPrefix("warning: ") { warnings.append(String(line.dropFirst(9))); continue }
            let kv = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            let v = String(kv[1])
            switch kv[0] {
            case "ipa": ipa = v
            case "bundle_id": bundleId = v
            case "app": app = Int64(v) ?? 0
            case "game": game = Int64(v) ?? 0
            case "shaders": shaders = Int64(v) ?? 0
            case "romfs": romfs = Int64(v) ?? 0
            case "aoc_full_bytes": aocFullBytes = Int64(v) ?? 0
            case "total": total = Int64(v) ?? 0
            case "needed": needed = Int64(v) ?? 0
            case "files": files = Int(v) ?? 0
            case "total_with_shaders": totalWithShaders = Int64(v) ?? 0
            case "total_without_shaders": totalWithoutShaders = Int64(v) ?? 0
            case "romfs_kind": romfsKind = v
            case "romfs_image_len": romfsImageLen = Int64(v) ?? 0
            case "containers": containers = Self.containerNames(v)
            case "system_bytes": systemBytes = Int64(v) ?? 0
            case "shaders_partial":
                shadersPartial = true
                let n = v.split(separator: "/").compactMap { Int($0) }
                if n.count == 2, n[0] > 0, n[1] > n[0] { shadersBuilt = n[0]; shadersInGame = n[1] }
            case "translator": translates = v == "1"
            default: break
            }
        }
    }

    /// The names of a `containers` value: separated by `;`, a `;` or a `%` in a name written `%3B` / `%25` (`ibuilder_export::container_list`; older exports wrote them as they are).
    static func containerNames(_ v: String) -> [String] {
        v.split(separator: ";").map { $0.replacingOccurrences(of: "%3B", with: ";").replacingOccurrences(of: "%25", with: "%") }
    }

    /// « Sans RomFS.img » applies: a full image (left out), or a DirectArchive .nsp/.xci game (its full image written beside the IPA).
    var canOmitRomfs: Bool { (romfsKind == "full" && romfs > 0) || romfsKind == "descriptor2" }

    /// The library is not finished: said, and asked about before the export when the exported app has no translator (whether the library is in it or beside it).
    var unfinishedShadersText: String? {
        guard shadersPartial else { return nil }
        if translates {
            return shadersInGame > 0
                ? String(localized: "Bibliothèque de shaders incomplète (\(shadersBuilt.formatted()) sur \(shadersInGame.formatted())) : l'app exportée traduira les shaders qui manquent pendant la partie, avec une courte pause la première fois.")
                : String(localized: "Bibliothèque de shaders incomplète : l'app exportée traduira les shaders qui manquent pendant la partie, avec une courte pause la première fois.")
        }
        guard shadersInGame > 0 else {
            return String(localized: "Bibliothèque de shaders incomplète : l'app exportée ne sait pas traduire les shaders qui manquent, des objets resteront invisibles en jeu. Touche d'abord « Reconstruire » sur la fiche du jeu : ce build la termine.")
        }
        return String(localized: "Bibliothèque de shaders incomplète (\(shadersBuilt.formatted()) sur \(shadersInGame.formatted())) : l'app exportée ne sait pas traduire les shaders qui manquent, des objets resteront invisibles en jeu. Touche d'abord « Reconstruire » sur la fiche du jeu : ce build la termine.")
    }

    /// The core's warnings, without the one `unfinishedShadersText` says in the app's language.
    var otherWarnings: [String] {
        unfinishedShadersText == nil ? warnings : warnings.filter { !$0.hasPrefix("Bibliothèque de shaders incomplète") }
    }

    /// The core's « the game stays in its .nsp / .xci »: the plan is always asked as a reference export, so it does not hold when the image goes with the IPA.
    static func saysGameStaysOut(_ warning: String) -> Bool { warning.hasPrefix("le jeu n'est pas dans l'IPA : importe ") }

    /// A warning of the core in the app's language (the core writes them in French); one this app does not know is shown as it is.
    static func shown(_ warning: String) -> String {
        if saysGameStaysOut(warning) {
            var names = String(warning.dropFirst("le jeu n'est pas dans l'IPA : importe ".count))
            if let end = names.range(of: " dans l'app exportée") { names = String(names[..<end.lowerBound]) }
            let keys = names.contains("(et prod.keys")
            if let from = names.range(of: " (et prod.keys") { names = String(names[..<from.lowerBound]) }
            if names == "son conteneur" {
                return String(localized: "Le jeu n'est pas dans l'IPA : importe son fichier (et prod.keys pour un .nsp ou un .xci) dans l'app exportée, avec ses boutons d'import.")
            }
            names = names.split(separator: ", ").map { $0.hasPrefix("games/") ? String($0.dropFirst(6)) : String($0) }.joined(separator: ", ")
            return keys ? String(localized: "Le jeu n'est pas dans l'IPA : importe \(names) et prod.keys dans l'app exportée, avec ses boutons d'import.")
                        : String(localized: "Le jeu n'est pas dans l'IPA : importe \(names) dans l'app exportée, avec ses boutons d'import.")
        }
        if warning.hasPrefix("les autres programmes du jeu") {
            return String(localized: "Les autres programmes du jeu restent liés à son fichier : importe-le aussi dans l'app exportée (avec prod.keys pour un .nsp ou un .xci).")
        }
        if warning.hasPrefix("ce jeu est une collection") {
            return String(localized: "Ce jeu est une collection : l'app exportée n'emporte que son programme principal, les autres jeux du menu n'y démarrent pas.")
        }
        return warning
    }

    /// What leaving the shader library out saves (the library's own files: its small tables stay).
    var shadersSaved: Int64 { max(0, totalWithShaders - totalWithoutShaders) }

    /// A full image replaces the index the plan counted (`romfs`) by the whole image; « sans les shaders » takes the library off the total.
    /// The plan is always asked WITH the library (`IPAExport.loadPlan`), so `total` and `needed` are the with-shaders figures.
    /// `withSystem`: the Miis and system archives go too.
    func totals(embedding: Bool, withoutShaders: Bool = false, withoutRomfs: Bool = false, withSystem: Bool = false) -> (total: Int64, needed: Int64) {
        let system = withSystem ? systemBytes : 0
        var (t, n) = (total + system, needed + system)
        if withoutRomfs && romfsKind == "full" {
            t = max(0, t - romfs)
            n = max(0, n - romfs)
        } else if withoutRomfs && romfsKind == "descriptor2" {
            // the index stays out of the IPA; the full image is written beside it (`Exports/<game>/RomFS.img`) for the player to import
            t = max(0, t - romfs)
            n = max(0, n - romfs) + romfsImageLen
        } else if embedding, romfsKind == "descriptor2" {
            let extra = max(0, romfsImageLen - romfs)
            // the temporary full image is written first, then copied into the archive: both exist at once
            t += extra
            n += extra * 2
        }
        if (withoutRomfs || embedding) && romfsKind == "descriptor2" {
            // the add-ons are then written whole (no container needed): a temporary image each, then its copy in the archive
            t += aocFullBytes
            n += aocFullBytes * 2
        }
        if withoutShaders {
            // the library leaves the IPA but is written beside it as `Exports/<game>/<id>.shaders.tar` (about its size): the space needed stays
            let shaderDelta = max(0, total - totalWithoutShaders)
            t = max(0, t - shaderDelta)
        }
        return (t, n)
    }
}

@MainActor
final class IPAExport: ObservableObject {
    @Published private(set) var plan: ExportPlanInfo?
    @Published private(set) var planError: String?
    /// Shared count of in-flight IPA exports so builds and plays never mutate Documents while an export copies it.
    private static var activeExports = 0
    static var isExporting: Bool { activeExports > 0 }

    @Published private(set) var running = false {
        didSet {
            guard running != oldValue else { return }
            Self.activeExports = max(0, Self.activeExports + (running ? 1 : -1))
            job?.end()
            job = running ? LongJob("export") : nil
        }
    }
    /// the game's slot is being swapped in so that the plan and the export read it (« Préparation du jeu… »)
    @Published private(set) var preparing = false
    @Published private(set) var phase = ""
    @Published private(set) var fraction = 0.0
    @Published private(set) var lines: [String] = []
    @Published private(set) var result: URL?
    @Published private(set) var resultSize: Int64 = 0
    @Published private(set) var resultNotes: [String] = []
    @Published private(set) var resultOmittedRomfs = false
    /// The RomFS.img the exported app asks for (« Sans RomFS.img »), in the game's export folder (`companionDir`).
    @Published private(set) var resultRomfs: URL?
    /// The `<id>.shaders.tar` the exported app asks for (« Sans les shaders »), in the game's export folder.
    @Published private(set) var resultShaderPack: URL?
    /// `Exports/<game>/` when the exported app needs a file from it.
    @Published private(set) var resultFolder: URL?
    @Published private(set) var resultCompletedAt: Date?
    @Published private(set) var failure: String?
    private var cancelFlag: CancelFlag?
    private var job: LongJob?
    private var startedAt = Date()

    nonisolated static var exportsDir: URL { Engine.documents.appendingPathComponent("Exports", isDirectory: true) }

    /// `Exports/<game>/`: the files an export « sans RomFS.img » or « sans les shaders » leaves out of the IPA, named as the exported app
    /// imports them (`RomFS.img`, `<id>.shaders.tar`). The exported app names the same folder in its instructions (`ExportedGame.companionFolderName`).
    nonisolated static func companionDir(for game: GameEntry) -> URL {
        exportsDir.appendingPathComponent(ExportedGame.companionFolderName(name: game.name, titleId: game.id), isDirectory: true)
    }

    /// The full image while the export writes it; `RomFS.img` once the IPA is written.
    nonisolated static let newRomfsName = ".RomFS.img.new"

    /// The last session was ended during an export (`sweepKilledExport` found what it left): said once in the library, or the player looks for a pack or an IPA that is not whole.
    nonisolated(unsafe) static var interruptedAtLaunch = false

    static var interruptedText: String {
        String(localized: "Un export a été interrompu : ses fichiers incomplets ont été supprimés. Refais-le et garde l'app ouverte jusqu'au bout.")
    }

    /// At launch (no export runs yet): what an export was writing when the app was killed, several GB of files that are not whole.
    nonisolated static func sweepKilledExport() {
        let fm = FileManager.default
        func sweep(_ dir: URL, inGameFolder: Bool) -> [String] {
            var gone: [String] = []
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            where ExportCompanionLogic.isKilledExportLeftover(name, inGameFolder: inGameFolder) {
                if (try? fm.removeItem(at: dir.appendingPathComponent(name))) != nil { gone.append(name) }
            }
            return gone
        }
        var gone = sweep(exportsDir, inGameFolder: false)
        for dir in (try? fm.contentsOfDirectory(at: exportsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let here = sweep(dir, inGameFolder: true)
            if !here.isEmpty { removeFolderIfDone(dir) }
            gone += here
        }
        interruptedAtLaunch = !gone.isEmpty
        if !gone.isEmpty { RunJournal.app("export : l'app a été fermée pendant un export, fichiers incomplets supprimés : \(gone.joined(separator: ", "))") }
    }

    /// Removes a file written for the export folder (and its line of `.ipa-export.tsv`), and the folder when nothing else is left in it.
    nonisolated static func discardCompanion(_ url: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        noteCompanion(url, written: false)
        removeFolderIfDone(url.deletingLastPathComponent())
    }

    /// `Exports/<game>/` goes once nothing but its `.ipa-export.tsv` is left in it (a file noted there was removed by hand).
    nonisolated static func removeFolderIfDone(_ dir: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              names.allSatisfy({ $0 == ExportCompanionLogic.recordName }) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// How a file is now, for `.ipa-export.tsv` (nil: not there).
    nonisolated static func companionStamp(_ url: URL) -> ExportCompanionLogic.Stamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), (a[.type] as? FileAttributeType) == .typeRegular,
              let size = (a[.size] as? NSNumber)?.int64Value, let date = a[.modificationDate] as? Date else { return nil }
        return ExportCompanionLogic.Stamp(size: size, mtimeMs: Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }

    private nonisolated static let companionLock = NSLock()

    /// The files the IPA export wrote in `folder`, as it wrote them (caller must hold `companionLock`).
    private nonisolated static func companionRecordUnlocked(_ folder: URL) -> [String: ExportCompanionLogic.Stamp] {
        let text = (try? String(contentsOf: folder.appendingPathComponent(ExportCompanionLogic.recordName), encoding: .utf8)) ?? ""
        return ExportCompanionLogic.parseRecord(text)
    }

    /// The files the IPA export wrote in `folder`, as it wrote them.
    nonisolated static func companionRecord(_ folder: URL) -> [String: ExportCompanionLogic.Stamp] {
        companionLock.lock()
        defer { companionLock.unlock() }
        return companionRecordUnlocked(folder)
    }

    /// Notes in `.ipa-export.tsv` that the export just wrote `url` (`written`), or forgets it. The record goes when it lists nothing.
    nonisolated static func noteCompanion(_ url: URL, written: Bool) {
        companionLock.lock()
        defer { companionLock.unlock() }
        let folder = url.deletingLastPathComponent()
        let file = folder.appendingPathComponent(ExportCompanionLogic.recordName)
        var record = companionRecordUnlocked(folder)
        let name = url.lastPathComponent, now = written ? companionStamp(url) : nil
        if record[name] == now { return }
        record[name] = now
        if record.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else {
            try? Data(ExportCompanionLogic.formatRecord(record).utf8).write(to: file, options: .atomic)
        }
    }

    /// The export wrote `url` and it was not replaced since (a pack shared from the game page and saved there is not).
    nonisolated static func writtenByExport(_ url: URL) -> Bool {
        companionLock.lock()
        defer { companionLock.unlock() }
        guard let now = companionStamp(url) else { return false }
        return companionRecordUnlocked(url.deletingLastPathComponent())[url.lastPathComponent] == now
    }

    /// After the IPA: what goes beside it in `Exports/<game>/`. A full RomFS.img already in Documents is hard-linked (same volume: no copy,
    /// no space), else copied; the shader library is packed as `<id>.shaders.tar`. Files of an earlier export that this one does not ask for go.
    nonisolated static func writeCompanions(game: GameEntry, folder: URL, romfs: URL?, linkRomfsFrom: URL?, shaders: Bool, cancel: CancelFlag,
                                            phase: @escaping @Sendable (String, Double) -> Void) async -> (romfs: URL?, pack: URL?, notes: [String]) {
        let fm = FileManager.default
        var notes: [String] = []
        var romfsOut = romfs
        let romfsDest = folder.appendingPathComponent("RomFS.img")
        let packDest = folder.appendingPathComponent("\(game.id.uppercased()).shaders.tar")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if let src = linkRomfsFrom {
            try? fm.removeItem(at: romfsDest)
            do {
                try fm.linkItem(at: src, to: romfsDest)
                romfsOut = romfsDest
                noteCompanion(romfsDest, written: true)
            } catch {
                do {
                    try fm.copyItem(at: src, to: romfsDest)
                    romfsOut = romfsDest
                    noteCompanion(romfsDest, written: true)
                } catch {
                    romfsOut = src
                    notes.append(String(localized: "RomFS.img n'a pas pu être placé dans le dossier d'export : utilise « Enregistrer RomFS.img »."))
                }
            }
        } else if let r = romfs {
            // same folder: a rename, never a copy
            if rename(r.path, romfsDest.path) == 0 {
                romfsOut = romfsDest
                noteCompanion(romfsDest, written: true)
            }
        } else if writtenByExport(romfsDest) {
            try? fm.removeItem(at: romfsDest)
            noteCompanion(romfsDest, written: false)
        }
        var packOut: URL?
        if shaders {
            let label = String(localized: "pack de shaders")
            phase(label, 0)
            try? fm.removeItem(at: packDest)
            switch await ShaderPackTransfer.exportPack(titleID: game.id, flags: game.flags, to: packDest, cancel: cancel, progress: { phase(label, $0) }) {
            case .success(let url):
                packOut = url
                noteCompanion(url, written: true)
            case .failure(let error):
                discardCompanion(packDest)
                notes.append(String(localized: "Pack de shaders non créé : \(error.localizedDescription) Partage-le depuis la fiche du jeu."))
            }
        } else if writtenByExport(packDest) {
            // the pack of an earlier export « sans les shaders »; one the user saved there from the game page stays
            discardCompanion(packDest)
        }
        removeFolderIfDone(folder)
        return (romfsOut, packOut, notes)
    }

    /// The one game the last build left in Documents (the framework, `extract/` and the profile are its): only it can be exported.
    nonisolated static func exportableGameId() -> String? {
        var buf = [CChar](repeating: 0, count: 64)
        guard ibuilder_export_built_game(Engine.documents.path, &buf, 64) == 0 else { return nil }
        return String(cString: buf)
    }

    /// The OTA engine host the next build/export is assembled with (`HostStore`), or nil for the bundled one.
    nonisolated static func activeHost() -> (sha: String, label: String)? {
        guard let st = HostStore.state(), !st.active.isEmpty,
              let e = st.entries.first(where: { $0.id == st.active }), !e.bundled else { return nil }
        return (e.id, e.title.isEmpty ? e.label : e.title)
    }

    nonisolated static func shaderPack(for game: GameEntry) -> URL {
        Engine.documents.appendingPathComponent("shaders", isDirectory: true)
            .appendingPathComponent(Engine.cacheDir(word: game.flags), isDirectory: true)
            .appendingPathComponent(game.id, isDirectory: true)
    }

    // MARK: - The C options (strings owned here, freed together)

    private final class COptions {
        var raw = ibuilder_export_options()
        private var owned: [UnsafeMutablePointer<CChar>] = []
        func str(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            owned.append(p)
            return UnsafePointer(p)
        }
        deinit { owned.forEach { free($0) } }
    }

    private func options(game: GameEntry, signing: ExportSettings.Signing, fullImage: URL?, icons: ExportIcons,
                         sink: Sink?, withoutShaders: Bool = false, withoutRomfs: Bool = false, withSystem: Bool = false, targetTvOS: Bool = false, entitlements: ExportEntitlements = ExportEntitlements()) -> COptions {
        let c = COptions()
        c.raw.struct_size = UInt32(MemoryLayout<ibuilder_export_options>.size)
        c.raw.app_bundle = c.str(Bundle.main.bundlePath)
        c.raw.documents_dir = c.str(Engine.documents.path)
        c.raw.out_dir = c.str(Self.exportsDir.path)
        c.raw.title_id = c.str(game.id)
        c.raw.game_name = c.str(game.name)
        c.raw.shader_pack = c.str(Self.shaderPack(for: game).path)
        if let fullImage { c.raw.full_image = c.str(fullImage.path) }
        if let a = icons.icon2x { c.raw.icon_2x = c.str(a.path) }
        if let b = icons.icon3x { c.raw.icon_3x = c.str(b.path) }
        if targetTvOS {
            if let a = icons.assetsCar ?? icons.iconTV { c.raw.icon_tv = c.str(a.path) }
            if let b = icons.iconTV2x { c.raw.icon_tv_2x = c.str(b.path) }
            if let a = icons.topShelf { c.raw.topshelf = c.str(a.path) }
            if let b = icons.topShelfWide { c.raw.topshelf_wide = c.str(b.path) }
        }
        if signing == .certificate {
            c.raw.flags |= UInt32(IBUILDER_EXPORT_IDENTITY)
            c.raw.sign = gameapp_sign
        }
        c.raw.flags |= UInt32(IBUILDER_EXPORT_KEEP_BRIDGE)   // a library is never sure to hold every shader the game asks for: the exported app translates them as this one does
        if withoutShaders { c.raw.flags |= UInt32(IBUILDER_EXPORT_NO_SHADERS) }
        if withoutRomfs { c.raw.flags |= UInt32(IBUILDER_EXPORT_NO_ROMFS) }
        if withSystem { c.raw.flags |= UInt32(IBUILDER_EXPORT_SYSTEM) }
        if targetTvOS { c.raw.flags |= UInt32(IBUILDER_EXPORT_TARGET_TVOS) }
        c.raw.flags |= entitlements.flagBits
        c.raw.free_bytes = Engine.freeBytes
        // The engine host in force: the chain stamped the game with a framework id that has the active OTA host folded in
        // (`HostStore.frameworkId`), so the export compares with THAT id (not the bundle's plain one) and the IPA carries it.
        c.raw.expected_framework_id = c.str(FrameworkCheck.appIdentity.frameworkId)
        if let host = Self.activeHost() {
            c.raw.host_sha = c.str(host.sha)
            c.raw.host_label = c.str(host.label)
        }
        if let sink {
            let user = Unmanaged.passUnretained(sink).toOpaque()
            c.raw.log = { user, _, line in
                guard let user, let line else { return }
                let s = String(cString: line)
                Unmanaged<Sink>.fromOpaque(user).takeUnretainedValue().log(s)
            }
            c.raw.log_user = user
            c.raw.progress = { user, _, _, text, fraction in
                guard let user else { return }
                Unmanaged<Sink>.fromOpaque(user).takeUnretainedValue().progress(text.map { String(cString: $0) } ?? "", fraction)
            }
            c.raw.progress_user = user
        }
        return c
    }

    /// Where the callbacks (any thread) land: the main actor's published state.
    private final class Sink {
        weak var owner: IPAExport?
        init(_ o: IPAExport) { owner = o }
        func log(_ s: String) {
            DispatchQueue.main.async { [weak owner] in owner?.append(s) }
        }
        func progress(_ phase: String, _ fraction: Double) {
            DispatchQueue.main.async { [weak owner] in owner?.setProgress(phase, fraction) }
        }
    }

    fileprivate func append(_ s: String) {
        lines.append(s)
        if lines.count > 60 { lines.removeFirst(lines.count - 60) }
    }
    fileprivate func setProgress(_ p: String, _ f: Double) {
        switch p {
        case "romfs": phase = String(localized: "image complète des fichiers du jeu")
        case "signature": phase = String(localized: "signature des exécutables")
        case "archive": phase = String(localized: "écriture de l'archive")
        default: phase = p
        }
        fraction = f
    }

    // MARK: - Plan

    func loadPlan(game: GameEntry, signing: ExportSettings.Signing) async {
        plan = nil
        planError = nil
        let needs = await Task.detached(priority: .userInitiated) { BuildSlots.needsActivation(game.id) }.value
        if needs {
            preparing = true
            let outcome = await BuildSlots.ensureActive(titleID: game.id)
            preparing = false
            if case .failed(let why) = outcome { planError = why; return }
        }
        let c = options(game: game, signing: signing, fullImage: nil, icons: ExportIcons(), sink: nil)
        let text: (Int32, String) = await Task.detached(priority: .userInitiated) {
            // with prod.keys loaded the export writes a .nsp/.xci game's add-ons whole: the plan then names no container for them
            _ = Engine.loadDirectKeys(reason: "export")
            var buf = [CChar](repeating: 0, count: 16384)
            let rc = ibuilder_export_plan(&c.raw, &buf, 16384)
            return (rc, String(cString: buf))
        }.value
        if text.0 < 0 {
            planError = text.1.isEmpty ? String(localized: "plan d'export impossible (\(text.0))") : text.1
        } else {
            plan = ExportPlanInfo(parsing: text.1)
        }
    }

    // MARK: - Export

    /// `embed`: write the game's files into the IPA as a full image (a DirectArchive game: read through its container and the
    /// keys, written to a temporary file, copied into the archive, removed).
    /// `withoutShaders`: « Sans les shaders »: the IPA does not carry the shader library (`IBUILDER_EXPORT_NO_SHADERS`).
    /// `withoutRomfs`: « Sans RomFS.img » (`IBUILDER_EXPORT_NO_ROMFS`): the IPA carries no game image; a DirectArchive game's full
    /// image is written beside it (`companionDir`) so that the exported app needs only that RomFS.img, never the container nor the keys.
    /// `withSystem`: the Miis and system archives of this app go too (`IBUILDER_EXPORT_SYSTEM`).
    /// `nasLink`: « Sauvegarde NAS », the NAS the exported app sends its saves to: written into the game's folder only while the IPA is
    /// written (`NASLink.url`), removed whatever the outcome.
    func start(game: GameEntry, signing: ExportSettings.Signing, embed: Bool, withoutShaders: Bool = false, withoutRomfs: Bool = false, withSystem: Bool = false, targetTvOS: Bool = false, entitlements: ExportEntitlements = ExportEntitlements(), nasLink: NASLink? = nil) {
        guard !running, !preparing else { return }
        running = true
        failure = nil
        result = nil
        resultNotes = []
        resultOmittedRomfs = false
        resultRomfs = nil
        resultShaderPack = nil
        resultFolder = nil
        resultCompletedAt = nil
        lines = []
        phase = String(localized: "préparation")
        fraction = 0
        ibuilder_export_reset_cancel()
        startedAt = Date()
        RunJournal.app("export IPA : début, \(game.id)\(withoutShaders ? ", sans les shaders" : "")\(withoutRomfs ? ", sans RomFS.img" : "")")
        let sessionCancel = CancelFlag()
        cancelFlag = sessionCancel
        let sink = Sink(self)
        let kind = plan?.romfsKind ?? ""
        let didOmitRomfs = withoutRomfs && (kind == "full" || kind == "descriptor2")
        let folder = Self.companionDir(for: game)
        // written under another name: an export that fails or is cancelled leaves the RomFS.img of the earlier one (`writeCompanions` puts it in its place)
        let besideImage = withoutRomfs && kind == "descriptor2" ? folder.appendingPathComponent(Self.newRomfsName) : nil
        let romfsRoom = (plan?.needed ?? 0) + (plan?.romfsImageLen ?? 0) + (withSystem ? plan?.systemBytes ?? 0 : 0)
        // a game whose RomFS.img is already a full image: linked into the folder once the IPA is written
        let linkRomfs = withoutRomfs && kind == "full" ? Engine.documents.appendingPathComponent("extract/RomFS.img") : nil
        Task.detached(priority: .userInitiated) { [self] in
            var full: URL?
            var rc: Int32 = 0
            var text = ""
            // the export reads Documents: the game must be the one in it (a slot swapped in, off the main thread; a no-op for the active game)
            if case .failed(let why) = BuildSlots.activate(titleID: game.id) {
                await MainActor.run { self.finish(failure: why) }
                return
            }
            if sessionCancel.isSet {
                await MainActor.run { self.finish(failure: String(localized: "export annulé")) }
                return
            }
            let tmpImage = Self.exportsDir.appendingPathComponent(".export-romfs-\(game.id).img")
            if targetTvOS { await Self.fetchTopShelfArt(for: game) }
            let icons = Self.writeIcons(for: game)
            defer {
                try? FileManager.default.removeItem(at: tmpImage)
                icons.all.forEach { try? FileManager.default.removeItem(at: $0) }
                withExtendedLifetime(sink) {}
            }
            // the full image: into the IPA (`embed`), or beside it as the RomFS.img the exported app imports (`withoutRomfs`)
            let imagePath: URL? = besideImage ?? (embed && kind == "descriptor2" ? tmpImage : nil)
            if let imagePath {
                try? FileManager.default.createDirectory(at: imagePath.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: imagePath)
                // no room for both: the image of the earlier export goes first
                if besideImage != nil {
                    let old = folder.appendingPathComponent("RomFS.img")
                    let free = (try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.int64Value
                    if let free, free < romfsRoom, Self.writtenByExport(old) {
                        try? FileManager.default.removeItem(at: old)
                        Self.noteCompanion(old, written: false)
                    }
                }
                await MainActor.run { self.phase = String(localized: "image complète des fichiers du jeu"); _ = Engine.loadDirectKeys(reason: "export") }
                if sessionCancel.isSet {
                    if let besideImage { Self.discardCompanion(besideImage) }
                    await MainActor.run { self.finish(failure: String(localized: "export annulé")) }
                    return
                }
                var buf = [CChar](repeating: 0, count: 2048)
                let o = await self.options(game: game, signing: signing, fullImage: nil, icons: ExportIcons(), sink: sink)
                let r = ibuilder_export_full_image(Engine.documents.path, imagePath.path, o.raw.log, o.raw.log_user,
                                                    o.raw.progress, o.raw.progress_user, &buf, 2048)
                if r != 0 {
                    let why = String(cString: buf)
                    if let besideImage { Self.discardCompanion(besideImage) }
                    await MainActor.run { self.finish(failure: why.isEmpty ? String(localized: "image complète impossible (\(r))") : why) }
                    return
                }
                full = imagePath
            }
            if sessionCancel.isSet {
                if let besideImage { Self.discardCompanion(besideImage) }
                await MainActor.run { self.finish(failure: String(localized: "export annulé")) }
                return
            }
            let o = await self.options(game: game, signing: signing, fullImage: full, icons: icons, sink: sink, withoutShaders: withoutShaders, withoutRomfs: withoutRomfs, withSystem: withSystem, targetTvOS: targetTvOS, entitlements: entitlements)
            // the NAS link travels in the game's folder (`documents/games/<id>/`) and is removed as soon as the IPA is written
            let linkFile = NASLink.url(titleID: game.id)
            try? FileManager.default.removeItem(at: linkFile)
            if let nasLink, !nasLink.write(to: linkFile) {
                await MainActor.run { self.append(String(localized: "NAS des sauvegardes : écriture impossible, l'IPA part sans elle")) }
            }
            // the add-ons of a .nsp/.xci game are written whole with these keys, so the exported app needs neither their container nor prod.keys
            _ = Engine.loadDirectKeys(reason: "export")
            do {
                defer { try? FileManager.default.removeItem(at: linkFile) }
                var buf = [CChar](repeating: 0, count: 32768)
                rc = ibuilder_export_ipa(&o.raw, &buf, 32768)
                text = String(cString: buf)
            }
            let (code, report) = (rc, text)
            // an incomplete report has no IPA to go with the image written beside it
            let wroteIPA = code == 0 && report.split(separator: "\n").contains { $0.hasPrefix("ipa=") }
            var companions: (romfs: URL?, pack: URL?, notes: [String]) = (nil, nil, [])
            if wroteIPA {
                companions = await Self.writeCompanions(game: game, folder: folder, romfs: besideImage, linkRomfsFrom: linkRomfs,
                                                        shaders: withoutShaders, cancel: sessionCancel) { p, f in
                    DispatchQueue.main.async { [weak self] in self?.setProgress(p, f) }
                }
            } else if let besideImage {
                Self.discardCompanion(besideImage)
            }
            // « Annuler l'export » during the files beside the IPA: nothing of this export stays
            if wroteIPA && sessionCancel.isSet {
                for line in report.split(separator: "\n") where line.hasPrefix("ipa=") {
                    try? FileManager.default.removeItem(atPath: String(line.dropFirst(4)))
                }
                if let r = companions.romfs, r.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { Self.discardCompanion(r) }
                if let p = companions.pack { Self.discardCompanion(p) }
                await MainActor.run { self.finish(failure: String(localized: "export annulé")) }
                return
            }
            let done = companions
            await MainActor.run {
                if code == 0 {
                    self.finish(report: report, omittedRomfs: didOmitRomfs)
                    if self.result != nil {
                        self.resultRomfs = done.romfs
                        self.resultShaderPack = done.pack
                        // the folder only when a file really is in it (a RomFS.img that could not be placed stays in extract/)
                        self.resultFolder = [done.romfs, done.pack].compactMap { $0 }
                            .first { $0.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL }
                            .map { $0.deletingLastPathComponent() }
                        self.resultNotes += done.notes
                    }
                } else { self.finish(failure: report.isEmpty ? String(localized: "export impossible (\(code))") : report) }
            }
        }
    }

    func cancel() {
        guard running else { return }
        cancelFlag?.set()
        ibuilder_export_cancel()
        phase = String(localized: "annulation…")
    }

    private func finish(report: String, omittedRomfs: Bool) {
        var path = ""
        var notes: [String] = []
        var signedNoted = false
        for line in report.split(separator: "\n") {
            if line.hasPrefix("ipa=") { path = String(line.dropFirst(4)) }
            else if line.hasPrefix("warning: ") { notes.append(String(line.dropFirst(9))) }
            else if line.hasPrefix("signed\t") {
                let f = line.split(separator: "\t")
                if f.count >= 4, !signedNoted {
                    signedNoted = true
                    notes.append(String(localized: "signé : \(String(f[3]))"))
                }
            }
        }
        guard !path.isEmpty else {
            finish(failure: String(localized: "rapport d'export incomplet"))
            return
        }
        result = URL(fileURLWithPath: path)
        resultSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        resultNotes = notes
        resultOmittedRomfs = omittedRomfs
        resultCompletedAt = Date()
        cancelFlag = nil
        running = false
        fraction = 1
        phase = String(localized: "terminé")
        RunJournal.app("export IPA : terminé en \(Int(Date().timeIntervalSince(startedAt))) s, \(byteText(resultSize))")
    }

    private func finish(failure message: String) {
        failure = message
        RunJournal.app("export IPA : arrêté après \(Int(Date().timeIntervalSince(startedAt))) s, \(message)")
        cancelFlag = nil
        running = false
        phase = ""
    }

    // MARK: - The cover as the icons each platform reads

    /// The game's cover rendered at every size an export can declare: the two square iOS icons
    /// (120/180 px) and the tvOS brand images (400x240 + @2x home-screen icon, Top Shelf banners).
    /// tvOS reads `CFBundlePrimaryIcon` as the name of the 400x240 file; without it the TV home
    /// screen shows the placeholder tile while installers show the square icon.
    struct ExportIcons {
        var icon2x: URL?
        var icon3x: URL?
        var iconTV: URL?
        var iconTV2x: URL?
        var topShelf: URL?
        var topShelfWide: URL?
        /// The layered tvOS catalog (`Assets.car`) the home screen actually
        /// reads; passed through the icon_tv field (the Rust side tells a
        /// .car from a PNG by extension) in place of the loose TV PNG.
        var assetsCar: URL?
        var all: [URL] { [icon2x, icon3x, iconTV, iconTV2x, topShelf, topShelfWide, assetsCar].compactMap { $0 } }
    }

    nonisolated private static func writeIcons(for game: GameEntry) -> ExportIcons {
        // Every place a cover can live, in order. A candidate only counts when it actually
        // decodes to a non-blank image: an empty/invalid/white `game.icon` used to short-circuit
        // the disk fallback (`game.icon ?? diskIcon`) and the export shipped no TV icon at all,
        // so the TV home screen showed the white placeholder tile.
        let docs = Engine.documents
        // The user-chosen cover first: it may be a high-resolution wide
        // image, while `game.icon` can be the package's cached 256px icon
        // and would shadow it (0.3.36 Top Shelf clarity).
        let candidates: [Data?] = [
            FileManager.default.contents(atPath: docs.appendingPathComponent("games/\(game.id)/cover.jpg").path),
            FileManager.default.contents(atPath: docs.appendingPathComponent("games/\(game.id)/topshelf.jpg").path),
            game.icon,
            FileManager.default.contents(atPath: docs.appendingPathComponent("games/\(game.id)/icon.jpg").path),
            FileManager.default.contents(atPath: docs.appendingPathComponent("extract/icon.jpg").path),
        ]
        var image: CGImage?
        // Prefer the widest, highest-resolution candidate: a small square
        // chosen cover must not shadow the auto-fetched HD wide art, and a
        // user-chosen HD wide cover still wins over everything.
        var bestScore = -1.0
        for (index, data) in candidates.enumerated() {
            guard let data, !data.isEmpty,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  decoded.width > 0, decoded.height > 0, !Self.isBlank(decoded) else { continue }
            let wide = Double(decoded.width) / Double(max(1, decoded.height))
            var score = Double(decoded.width) * min(wide, 2.7)
            if index == 0 && decoded.width >= 1024 && wide > 1.4 { score *= 4 }  // user HD wide cover first
            if score > bestScore { bestScore = score; image = decoded }
        }
        // The original cover is drawn straight into each rendition (high
        // interpolation in draw). 0.3.34 first upscaled it stepwise
        // (256px -> 2560px); the Top Shelf then came out completely black
        // on the TV, so that step is gone. `original` is kept so a
        // rendition that somehow renders blank can fall back to it.
        let original = image
        let dir = FileManager.default.temporaryDirectory
        func draw(into ctx: CGContext, width: Int, height: Int, fitWhole: Bool = true) {
            ctx.interpolationQuality = .high
            // Opaque ground first: a transparent/white source can never render as a white tile.
            ctx.setFillColor(red: 0.07, green: 0.07, blue: 0.10, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if let image {
                let w = CGFloat(image.width), h = CGFloat(image.height)
                let tw = CGFloat(width), th = CGFloat(height)
                if fitWhole {
                    // Icons and Top Shelf (0.3.48): the whole art, never cropped --
                    // aspect-fit centred, and the bands the fit leaves are
                    // filled by mirroring the art's own edges outward, so
                    // the banner stays one continuous layer edge to edge
                    // (no dimmed copy behind, the two-layer look rejected
                    // in 0.3.44; no centre-crop eating the title either).
                    let scale = min(tw / w, th / h)
                    let dw = w * scale, dh = h * scale
                    let x0 = (tw - dw) / 2, y0 = (th - dh) / 2
                    // Mirrored tiles either side / above-below until the
                    // rendition is covered; odd tiles flip at the seam.
                    let nx = dw > 0 ? Int(ceil(tw / dw)) : 0
                    let ny = dh > 0 ? Int(ceil(th / dh)) : 0
                    for i in -nx...nx {
                        for j in -ny...ny {
                            if i == 0 && j == 0 { continue }
                            if dw >= tw - 0.5 && i != 0 { continue }
                            if dh >= th - 0.5 && j != 0 { continue }
                            ctx.saveGState()
                            var rx = x0 + CGFloat(i) * dw
                            var ry = y0 + CGFloat(j) * dh
                            if i % 2 != 0 {
                                // Flip the neighbouring tile about the seam
                                // at x0 + i*dw into this tile's span.
                                ctx.translateBy(x: 2 * (x0 + CGFloat(i) * dw), y: 0)
                                ctx.scaleBy(x: -1, y: 1)
                                rx = x0 + CGFloat(i - 1) * dw
                            }
                            if j % 2 != 0 {
                                ctx.translateBy(x: 0, y: 2 * (y0 + CGFloat(j) * dh))
                                ctx.scaleBy(x: 1, y: -1)
                                ry = y0 + CGFloat(j - 1) * dh
                            }
                            ctx.draw(image, in: CGRect(x: rx, y: ry, width: dw, height: dh))
                            ctx.restoreGState()
                        }
                    }
                    ctx.draw(image, in: CGRect(x: x0, y: y0, width: dw, height: dh))
                } else {
                    // Icons: single layer, aspect-fill (0.3.44), centre-cropped.
                    let scale = max(tw / w, th / h)
                    ctx.draw(image, in: CGRect(x: (tw - w * scale) / 2, y: (th - h * scale) / 2, width: w * scale, height: h * scale))
                }
            } else {
                // No usable cover anywhere: a generated tile (initials on a colour), never blank.
                let colours: [(CGFloat, CGFloat, CGFloat)] = [(0.42, 0.29, 0.85), (0.85, 0.20, 0.18), (0.18, 0.70, 0.63),
                                                              (0.24, 0.55, 1.0), (1.0, 0.55, 0.24), (0.55, 0.78, 0.29)]
                var h: UInt32 = 5381
                for u in game.name.unicodeScalars { h = (h &* 33) &+ u.value }
                let c = colours[Int(h % UInt32(colours.count))]
                ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                let initials = game.name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
                let text = (initials.isEmpty ? "?" : initials) as CFString
                let fontSize = CGFloat(min(width, height)) * 0.42
                let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
                let attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                              kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)]
                if let attr = CFAttributedStringCreate(nil, text, attrs as CFDictionary) {
                    let line = CTLineCreateWithAttributedString(attr)
                    let bounds = CTLineGetBoundsWithOptions(line, [])
                    ctx.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX,
                                               y: (CGFloat(height) - bounds.height) / 2 - bounds.minY)
                    CTLineDraw(line, ctx)
                }
            }
        }
        func png(_ width: Int, _ height: Int, _ name: String, fitWhole: Bool = false) -> URL? {
            let space = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            draw(into: ctx, width: width, height: height, fitWhole: fitWhole)
            guard let out = ctx.makeImage() else { return nil }
            // Non-blank check: a rendition that rendered blank (all white,
            // transparent or black) must never ship -- the TV shows it as a
            // black Top Shelf. Fall back to the original cover image.
            let chosen = (!Self.isBlank(out) || original == nil) ? out : original!
            let url = dir.appendingPathComponent("\(game.id)-\(name)")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, chosen, nil)
            return CGImageDestinationFinalize(dest) ? url : nil
        }
        // The layered catalog for the TV home screen: patch the CI-compiled
        // placeholder template's renditions with this cover (TVIconCar).
        // Without the template (a local build that never generated it) the
        // export falls back to the loose PNGs alone.
        var assetsCar: URL?
        if let templateURL = Bundle.main.url(forResource: "TVIconTemplate", withExtension: "bin"),
           let template = try? Data(contentsOf: templateURL),
           let car = TVIconCar.make(template: template, render: { width, height in
               var pixels = Data(count: width * height * 4)
               let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
                   guard let base = buffer.baseAddress,
                         let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                 | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
                   draw(into: ctx, width: width, height: height)
                   return true
               }
               return ok ? pixels : nil
           }) {
            let url = dir.appendingPathComponent("\(game.id)-Assets.car")
            if (try? car.write(to: url)) != nil { assetsCar = url }
        }
        return ExportIcons(
            icon2x: png(120, 120, "GameIcon60x60@2x.png"),
            icon3x: png(180, 180, "GameIcon60x60@3x.png"),
            iconTV: png(400, 240, "GameIconTV.png"),
            iconTV2x: png(800, 480, "GameIconTV@2x.png"),
            topShelf: png(1920, 720, "TopShelf.png", fitWhole: true),
            topShelfWide: png(2320, 720, "TopShelfWide.png", fitWhole: true),
            assetsCar: assetsCar)
    }
    /// Auto HD wide art for the Top Shelf (0.3.39): the Switch icon is only
    /// 256px, so a full-screen banner from it alone is soft. Before a tvOS
    /// export, look the game up on Steam's public store search (no key) and
    /// cache its library hero (1920px wide) as `games/<id>/topshelf.jpg`.
    /// Best-effort with short timeouts: any failure keeps the local cover.
    /// A user-chosen HD wide cover, or an already cached hero, skips this.
    nonisolated private static func fetchTopShelfArt(for game: GameEntry) async {
        let dir = Engine.documents.appendingPathComponent("games/\(game.id)")
        func decoded(_ url: URL) -> CGImage? {
            guard let data = FileManager.default.contents(atPath: url.path), !data.isEmpty,
                  let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        if let cover = decoded(dir.appendingPathComponent("cover.jpg")),
           cover.width >= 1024, Double(cover.width) / Double(max(1, cover.height)) > 1.4 { return }
        if let cached = decoded(dir.appendingPathComponent("topshelf.jpg")), cached.width >= 616 { return }
        func norm(_ t: String) -> String {
            t.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        }
        let wanted = norm(game.name)
        guard wanted.count >= 3,
              let term = game.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://store.steampowered.com/api/storesearch/?term=\(term)&l=en&cc=US") else { return }
        var req = URLRequest(url: searchURL, timeoutInterval: 8)
        req.setValue("iBuilderNX TopShelf", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return }
        // Exact normalized name wins; otherwise a close containment match,
        // shortest first so DLC ("... - Special Suits") never beats the game.
        let ranked = items.compactMap { item -> (Int, Int)? in
            guard let id = item["id"] as? Int, let name = item["name"] as? String else { return nil }
            let n = norm(name)
            if n == wanted { return (0, id) }
            if n.hasPrefix(wanted) || wanted.hasPrefix(n), abs(n.count - wanted.count) <= 12 { return (1 + abs(n.count - wanted.count), id) }
            return nil
        }.sorted { $0.0 < $1.0 }
        guard let appID = ranked.first?.1 else { return }
        for asset in ["library_hero.jpg", "capsule_616x353.jpg", "header.jpg"] {
            guard let url = URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/\(appID)/\(asset)") else { continue }
            var r = URLRequest(url: url, timeoutInterval: 10)
            r.setValue("iBuilderNX TopShelf", forHTTPHeaderField: "User-Agent")
            guard let (img, resp) = try? await URLSession.shared.data(for: r),
                  (resp as? HTTPURLResponse)?.statusCode == 200, img.count > 10_000,
                  let src = CGImageSourceCreateWithData(img as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  decoded.width >= 616, !Self.isBlank(decoded) else { continue }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? img.write(to: dir.appendingPathComponent("topshelf.jpg"), options: .atomic)
            return
        }
    }

    /// True when every sampled pixel is (near-)white, transparent or black: a placeholder, not a cover.
    nonisolated private static func isBlank(_ image: CGImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var allWhite = true, allBlack = true
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            if a > 16 {
                if pixels[i] < 240 || pixels[i + 1] < 240 || pixels[i + 2] < 240 { allWhite = false }
                if pixels[i] > 8 || pixels[i + 1] > 8 || pixels[i + 2] > 8 { allBlack = false }
            }
        }
        return allWhite || allBlack
    }
}
