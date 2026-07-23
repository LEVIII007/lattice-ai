import Foundation

enum ObsidianVaultServiceTests {
    static func run() {
        testSaveCreatesReadableTaskAndDefaultFolders()
        testSaveCreatesDurableCustomFolder()
        testUnsafeFolderFallsBackToDefault()
        testRejectsFoldersThatAreNotVaults()
    }

    private static func testSaveCreatesReadableTaskAndDefaultFolders() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeflow-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try! FileManager.default.createDirectory(
            at: root.appendingPathComponent(".obsidian", isDirectory: true),
            withIntermediateDirectories: true
        )

        let screenshotData = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let context = AppContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "Pricing psychology",
            selectedText: nil,
            currentActivity: "The user is reading an article about pricing psychology.",
            contextSystemPrompt: nil,
            contextPrompt: nil,
            screenshotDataURL: "data:image/jpeg;base64,\(screenshotData.base64EncodedString())",
            screenshotMimeType: "image/jpeg",
            screenshotError: nil
        )
        let draft = BrainCaptureDraft(
            type: .task,
            title: "Discuss pricing direction with Rahul",
            summary: "Discuss the pricing direction before the next Voice Slides planning session.",
            project: "Voice Slides",
            folderPath: "Tasks",
            tags: ["pricing", "planning"],
            dueDate: "2026-07-17",
            sourceNote: nil
        )

        let saved = try! ObsidianVaultService(vaultPath: root.path).save(
            draft: draft,
            rawTranscript: "Remind me to discuss pricing with Rahul next Thursday.",
            cleanedTranscript: "Discuss pricing with Rahul next Thursday.",
            context: context,
            capturedAt: Date(timeIntervalSince1970: 0)
        )

        let markdown = try! String(contentsOf: saved.noteURL, encoding: .utf8)
        expect(markdown.hasPrefix("---\n"), "Frontmatter must use real line breaks")
        expect(saved.noteURL.lastPathComponent == "Discuss pricing direction with Rahul.md", "Filename should be human-readable")
        expect(saved.noteURL.deletingLastPathComponent().lastPathComponent == "Tasks", "Task should be saved in Tasks")
        expect(!markdown.contains("\n# Discuss pricing direction with Rahul\n"), "Filename is the note title; do not duplicate it in the body")
        expect(!markdown.contains("\\n"), "Markdown must not contain escaped newline text")
        expect(markdown.contains("type: task"), "Task type was not written")
        expect(markdown.contains("created: 1970-01-01"), "Created date should be readable")
        expect(markdown.contains("- [ ] Discuss pricing direction with Rahul"), "Task checkbox was not written")
        expect(markdown.contains("[[Voice Slides]]"), "Project graph link was not written")
        expect(markdown.contains("> [!info]- Capture details"), "Raw capture details should be collapsed")
        expect(markdown.contains("![[Freeflow Brain/Assets/"), "Screenshot embed was not written")
        expect(saved.screenshotURL.map { FileManager.default.fileExists(atPath: $0.path) } == true, "Screenshot file was not written")
        for folder in ObsidianVaultService.defaultFolderNames {
            let folderURL = root
                .appendingPathComponent(ObsidianVaultService.brainFolderName, isDirectory: true)
                .appendingPathComponent(folder, isDirectory: true)
            expect(FileManager.default.fileExists(atPath: folderURL.path), "\(folder) default folder was not created")
        }
    }

    private static func testSaveCreatesDurableCustomFolder() {
        let root = makeVault()
        defer { try? FileManager.default.removeItem(at: root) }

        let saved = try! ObsidianVaultService(vaultPath: root.path).save(
            draft: BrainCaptureDraft(
                type: .note,
                title: "Review onboarding flow",
                summary: "Capture feedback for the Mindtickle onboarding flow.",
                project: "Mindtickle",
                folderPath: "Projects/Mindtickle",
                tags: ["onboarding"],
                dueDate: nil,
                sourceNote: nil
            ),
            rawTranscript: "For Mindtickle, review the onboarding flow.",
            cleanedTranscript: "Review the Mindtickle onboarding flow.",
            context: sampleContext(),
            capturedAt: Date(timeIntervalSince1970: 1)
        )

        expect(
            saved.noteURL.deletingLastPathComponent().path.hasSuffix("Freeflow Brain/Projects/Mindtickle"),
            "A safe, durable custom folder should be created"
        )
    }

    private static func testUnsafeFolderFallsBackToDefault() {
        let root = makeVault()
        defer { try? FileManager.default.removeItem(at: root) }

        let saved = try! ObsidianVaultService(vaultPath: root.path).save(
            draft: BrainCaptureDraft(
                type: .idea,
                title: "Create a learning loop",
                summary: "An idea for a lightweight learning loop.",
                project: nil,
                folderPath: "../../Outside Brain",
                tags: [],
                dueDate: nil,
                sourceNote: nil
            ),
            rawTranscript: "Create a learning loop.",
            cleanedTranscript: "Create a learning loop.",
            context: sampleContext(),
            capturedAt: Date(timeIntervalSince1970: 2)
        )

        expect(saved.noteURL.deletingLastPathComponent().lastPathComponent == "Ideas", "Unsafe paths must fall back to the default folder")
    }

    private static func testRejectsFoldersThatAreNotVaults() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeflow-not-a-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        do {
            _ = try ObsidianVaultService(vaultPath: root.path)
            fatalError("Expected a non-vault folder to be rejected")
        } catch ObsidianVaultError.notAnObsidianVault {
            return
        } catch {
            fatalError("Expected notAnObsidianVault, got \(error)")
        }
    }

    private static func makeVault() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeflow-vault-test-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(
            at: root.appendingPathComponent(".obsidian", isDirectory: true),
            withIntermediateDirectories: true
        )
        return root
    }

    private static func sampleContext() -> AppContext {
        AppContext(
            appName: "FreeFlow",
            bundleIdentifier: "com.synthiolabs.lattice",
            windowTitle: "Capture",
            selectedText: nil,
            currentActivity: "The user is recording a Brain Capture.",
            contextSystemPrompt: nil,
            contextPrompt: nil,
            screenshotDataURL: nil,
            screenshotMimeType: nil,
            screenshotError: nil
        )
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fatalError(message)
        }
    }
}
