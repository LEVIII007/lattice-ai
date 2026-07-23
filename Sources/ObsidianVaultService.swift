import Foundation

struct ObsidianSavedCapture {
    let noteURL: URL
    let screenshotURL: URL?
}

enum ObsidianVaultError: LocalizedError {
    case vaultNotConfigured
    case vaultNotFound(String)
    case notAnObsidianVault(String)
    case invalidScreenshot

    var errorDescription: String? {
        switch self {
        case .vaultNotConfigured:
            return "Choose an Obsidian vault in Settings before using Brain Capture."
        case .vaultNotFound(let path):
            return "The selected Obsidian vault no longer exists: \(path)"
        case .notAnObsidianVault(let path):
            return "The selected folder is not an Obsidian vault: \(path)"
        case .invalidScreenshot:
            return "The captured screenshot could not be saved."
        }
    }
}

struct ObsidianVaultService {
    static let brainFolderName = "Freeflow Brain"
    static let defaultFolderNames = ["Inbox", "Tasks", "Library", "Ideas", "Decisions"]

    let vaultURL: URL
    private let fileManager = FileManager.default

    init(vaultPath: String) throws {
        let trimmedPath = vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw ObsidianVaultError.vaultNotConfigured
        }
        vaultURL = URL(fileURLWithPath: trimmedPath, isDirectory: true)
        try Self.validateVault(at: vaultURL)
    }

    static func validateVault(at url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ObsidianVaultError.vaultNotFound(url.path)
        }
        let configurationURL = url.appendingPathComponent(".obsidian", isDirectory: true)
        guard FileManager.default.fileExists(atPath: configurationURL.path) else {
            throw ObsidianVaultError.notAnObsidianVault(url.path)
        }
    }

    func save(
        draft: BrainCaptureDraft,
        rawTranscript: String,
        cleanedTranscript: String,
        context: AppContext,
        capturedAt: Date = Date()
    ) throws -> ObsidianSavedCapture {
        let normalizedDraft = draft.normalized(fallbackTranscript: cleanedTranscript)
        let rootURL = vaultURL.appendingPathComponent(Self.brainFolderName, isDirectory: true)
        let assetsURL = rootURL.appendingPathComponent("Assets", isDirectory: true)
        try Self.createDefaultFolders(in: rootURL, fileManager: fileManager)
        let noteFolderURL = Self.noteFolderURL(for: normalizedDraft, rootURL: rootURL)
        try fileManager.createDirectory(at: noteFolderURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: assetsURL, withIntermediateDirectories: true)

        let identifier = Self.captureIdentifier(for: capturedAt, title: normalizedDraft.title)
        let screenshotURL = try saveScreenshot(
            dataURL: context.screenshotDataURL,
            defaultMimeType: context.screenshotMimeType,
            identifier: identifier,
            assetsURL: assetsURL
        )

        let noteURL = Self.uniqueNoteURL(
            title: normalizedDraft.title,
            in: noteFolderURL,
            fileManager: fileManager
        )
        let markdown = Self.markdown(
            draft: normalizedDraft,
            rawTranscript: rawTranscript,
            cleanedTranscript: cleanedTranscript,
            context: context,
            capturedAt: capturedAt,
            screenshotURL: screenshotURL
        )
        try markdown.write(to: noteURL, atomically: true, encoding: .utf8)
        return ObsidianSavedCapture(noteURL: noteURL, screenshotURL: screenshotURL)
    }

    private static func createDefaultFolders(in rootURL: URL, fileManager: FileManager) throws {
        for folderName in defaultFolderNames {
            try fileManager.createDirectory(
                at: rootURL.appendingPathComponent(folderName, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
    }

    private static func noteFolderURL(for draft: BrainCaptureDraft, rootURL: URL) -> URL {
        let path = validatedFolderPath(draft.folderPath) ?? [draft.type.defaultFolderName]
        return path.reduce(rootURL) { partialURL, component in
            partialURL.appendingPathComponent(component, isDirectory: true)
        }
    }

    /// Keeps model-proposed folders inside the Brain and prevents a one-off
    /// capture from creating a deeply nested or machine-named filing system.
    private static func validatedFolderPath(_ proposedPath: String?) -> [String]? {
        guard let proposedPath else { return nil }
        let components = proposedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

        guard (1...2).contains(components.count),
              components.allSatisfy(isSafeFolderName) else {
            return nil
        }
        return components
    }

    private static func isSafeFolderName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 50, name != ".", name != ".." else {
            return false
        }
        let allowed = CharacterSet.alphanumerics
            .union(.whitespaces)
            .union(CharacterSet(charactersIn: "-&'()"))
        return name.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static func uniqueNoteURL(
        title: String,
        in folderURL: URL,
        fileManager: FileManager
    ) -> URL {
        let baseName = readableFileName(from: title)
        var candidate = folderURL.appendingPathComponent("\(baseName).md", isDirectory: false)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = folderURL.appendingPathComponent("\(baseName) \(suffix).md", isDirectory: false)
            suffix += 1
        }
        return candidate
    }

    private static func readableFileName(from title: String) -> String {
        let prohibited = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = title
            .components(separatedBy: prohibited)
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "Untitled capture" : cleaned).prefix(120))
    }

    private func saveScreenshot(
        dataURL: String?,
        defaultMimeType: String?,
        identifier: String,
        assetsURL: URL
    ) throws -> URL? {
        guard let dataURL, !dataURL.isEmpty else { return nil }
        let components = dataURL.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard components.count == 2,
              let imageData = Data(base64Encoded: String(components[1])) else {
            throw ObsidianVaultError.invalidScreenshot
        }

        let mimeType: String
        if let declared = components.first?.split(separator: ";").first,
           declared.hasPrefix("data:") {
            mimeType = String(declared.dropFirst(5))
        } else {
            mimeType = defaultMimeType ?? "image/jpeg"
        }
        let fileExtension = mimeType.lowercased().contains("png") ? "png" : "jpg"
        let url = assetsURL.appendingPathComponent("\(identifier).\(fileExtension)")
        try imageData.write(to: url, options: .atomic)
        return url
    }

    private static func markdown(
        draft: BrainCaptureDraft,
        rawTranscript: String,
        cleanedTranscript: String,
        context: AppContext,
        capturedAt: Date,
        screenshotURL: URL?
    ) -> String {
        let createdDate = displayDate(capturedAt)
        var frontmatter = [
            "type: \(draft.type.rawValue)",
            "created: \(createdDate)",
            "source: \(yamlString(context.appName ?? "Unknown"))"
        ]
        if let dueDate = draft.dueDate {
            frontmatter.append("due: \(yamlString(dueDate))")
        }
        if !draft.tags.isEmpty {
            frontmatter.append("tags: [\(draft.tags.map(yamlString).joined(separator: ", "))]")
        }

        var sections = ["---", frontmatter.joined(separator: "\n"), "---", "", draft.summary]

        if draft.type == .task || draft.type == .reminder {
            sections += ["", "## Next step", "", "- [ ] \(draft.title)"]
        }
        if let sourceNote = draft.sourceNote {
            sections += ["", "## Why keep this", "", sourceNote]
        }
        if let project = draft.project {
            sections += ["", "## Related", "", "[[\(project)]]"]
        }

        let transcript = nonEmpty(cleanedTranscript) ?? nonEmpty(rawTranscript)
        let captureDetails = detailLines(
            context: context,
            capturedAt: capturedAt,
            screenshotURL: screenshotURL,
            transcript: transcript
        )
        if !captureDetails.isEmpty {
            sections += ["", "> [!info]- Capture details"] + captureDetails.map { "> \($0)" }
        }

        return sections.joined(separator: "\n") + "\n"
    }

    private static func detailLines(
        context: AppContext,
        capturedAt: Date,
        screenshotURL: URL?,
        transcript: String?
    ) -> [String] {
        var lines = ["Saved: \(displayDateTime(capturedAt))"]
        if let appName = nonEmpty(context.appName) {
            lines.append("Source: \(appName)")
        }
        if let windowTitle = nonEmpty(context.windowTitle) {
            lines.append("Window: \(windowTitle)")
        }
        if let screenshotURL {
            lines += ["", "![[\(brainFolderName)/Assets/\(screenshotURL.lastPathComponent)]]"]
        }
        if let activity = nonEmpty(context.contextSummary) {
            lines += ["", "**Source context**: \(activity)"]
        }
        if let transcript {
            lines += ["", "**What I said**: \(transcript.replacingOccurrences(of: "\n", with: "\n> "))"]
        }
        return lines
    }

    private static func captureIdentifier(for date: Date, title: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let sanitizedTitle = title
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let titlePart = sanitizedTitle.isEmpty ? "capture" : String(sanitizedTitle.prefix(60))
        return "\(formatter.string(from: date))-\(titlePart)"
    }

    private static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func displayDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func yamlString(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
