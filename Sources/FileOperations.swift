import Foundation

/// File moves behind Move to Trash, Move to Folder and Copy to Folder.
/// Every operation reports exactly what happened so it can be undone.
enum FileOperations {
    struct Moved {
        let from: URL
        let to: URL
    }

    struct Result {
        var done: [Moved] = []
        var failed: [URL] = []
    }

    static func trash(_ urls: [URL]) -> Result {
        var result = Result()
        for url in urls {
            var trashed: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                if let trashed = trashed as URL? { result.done.append(Moved(from: url, to: trashed)) }
            } catch {
                result.failed.append(url)
            }
        }
        return result
    }

    /// Moves files back to where they came from (undo for trash and move).
    static func putBack(_ moves: [Moved]) -> Result {
        var result = Result()
        for move in moves {
            do {
                try FileManager.default.moveItem(at: move.to, to: move.from)
                result.done.append(Moved(from: move.to, to: move.from))
            } catch {
                result.failed.append(move.to)
            }
        }
        return result
    }

    /// Moves or copies files into `folder`, renaming on conflict ("photo 2.jpg").
    static func transfer(_ urls: [URL], to folder: URL, move: Bool) -> Result {
        var result = Result()
        let fm = FileManager.default
        for url in urls {
            let destination = availableURL(for: url.lastPathComponent, in: folder)
            do {
                if move {
                    try fm.moveItem(at: url, to: destination)
                } else {
                    try fm.copyItem(at: url, to: destination)
                }
                result.done.append(Moved(from: url, to: destination))
            } catch {
                result.failed.append(url)
            }
        }
        return result
    }

    static func availableURL(for name: String, in folder: URL) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        repeat {
            let numbered = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = folder.appendingPathComponent(numbered)
            n += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }
}
