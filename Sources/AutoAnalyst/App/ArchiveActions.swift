import AppKit
import AutoAnalystCore
import UniformTypeIdentifiers

/// File-menu import/export of research, single profiles and CSV tables.
@MainActor
enum ArchiveActions {
    static func saveText(_ text: String, suggestedName: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName.replacingOccurrences(of: "/", with: "-") + "." + ext
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
    }

    static func saveData(_ data: Data, suggestedName: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName + "." + ext
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }

    static func exportArchive(_ state: AppState) {
        let archive = ResearchArchive(profiles: state.profiles, hypotheses: state.hypotheses, notes: state.notes,
                                      watchlist: state.watchlist, portfolio: state.portfolioModel.portfolio,
                                      alertRules: state.monitor.rules)
        do {
            saveData(try archive.encoded(), suggestedName: "AutoAnalyst research \(DateFormats.ymd.string(from: Date()))",
                     ext: ResearchArchive.fileExtension)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    static func exportProfile(_ profile: ThesisProfile) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(profile) else { return }
        saveData(data, suggestedName: profile.name, ext: ResearchArchive.fileExtension)
    }

    static func importArchive(_ state: AppState) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ResearchArchive.fileExtension) ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let archive = try ResearchArchive.decode(Data(contentsOf: url))
            var profiles = state.profiles, hypotheses = state.hypotheses, notes = state.notes, watchlist = state.watchlist
            var portfolio = state.portfolioModel.portfolio, rules = state.monitor.rules
            let summary = archive.merge(profiles: &profiles, hypotheses: &hypotheses, notes: &notes, watchlist: &watchlist,
                                        portfolio: &portfolio, alertRules: &rules)
            state.profiles = profiles
            state.hypotheses = hypotheses
            state.saveHypotheses()
            state.notes = notes
            state.saveNotes()
            if watchlist != state.watchlist {
                for t in watchlist where !state.watchlist.contains(t) { state.toggleWatchlist(t) }
            }
            state.portfolioModel.portfolio = portfolio
            state.portfolioModel.save()
            state.monitor.rules = rules
            state.monitor.save()
            let alert = NSAlert()
            alert.messageText = "Import complete"
            alert.informativeText = summary.description
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't import that file"
            alert.informativeText = "It doesn't look like an AutoAnalyst archive or profile. (\(error.localizedDescription))"
            alert.runModal()
        }
    }
}
