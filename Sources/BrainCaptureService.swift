import Foundation

enum BrainCaptureType: String, Codable, CaseIterable {
    case task
    case reminder
    case archive
    case note
    case idea
    case decision

    var defaultFolderName: String {
        switch self {
        case .task, .reminder:
            return "Tasks"
        case .archive:
            return "Library"
        case .note:
            return "Inbox"
        case .idea:
            return "Ideas"
        case .decision:
            return "Decisions"
        }
    }

    var displayName: String {
        rawValue.capitalized
    }
}

struct BrainCaptureDraft: Codable {
    let type: BrainCaptureType
    let title: String
    let summary: String
    let project: String?
    let folderPath: String?
    let tags: [String]
    let dueDate: String?
    let sourceNote: String?

    enum CodingKeys: String, CodingKey {
        case type
        case title
        case summary
        case project
        case folderPath = "folder_path"
        case tags
        case dueDate = "due_date"
        case sourceNote = "source_note"
    }

    static func fallback(from transcript: String) -> BrainCaptureDraft {
        let normalized = transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\n", with: " ")
        let title = String(normalized.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return BrainCaptureDraft(
            type: .note,
            title: title.isEmpty ? "Untitled capture" : title,
            summary: normalized,
            project: nil,
            folderPath: nil,
            tags: [],
            dueDate: nil,
            sourceNote: nil
        )
    }

    func normalized(fallbackTranscript: String) -> BrainCaptureDraft {
        let fallback = Self.fallback(from: fallbackTranscript)
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedProject = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedFolderPath = folderPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSourceNote = sourceNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDueDate = dueDate?.trimmingCharacters(in: .whitespacesAndNewlines)

        return BrainCaptureDraft(
            type: type,
            title: cleanedTitle.isEmpty ? fallback.title : cleanedTitle,
            summary: cleanedSummary.isEmpty ? fallback.summary : cleanedSummary,
            project: cleanedProject?.isEmpty == false ? cleanedProject : nil,
            folderPath: cleanedFolderPath?.isEmpty == false ? cleanedFolderPath : nil,
            tags: Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty })).sorted(),
            dueDate: cleanedDueDate?.isEmpty == false ? cleanedDueDate : nil,
            sourceNote: cleanedSourceNote?.isEmpty == false ? cleanedSourceNote : nil
        )
    }
}

enum BrainCaptureError: LocalizedError {
    case missingAPIKey
    case invalidResponse(String)
    case requestFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "An API key is required to organize a Brain Capture."
        case .invalidResponse(let message):
            return "Brain Capture returned an invalid response: \(message)"
        case .requestFailed(let statusCode, let message):
            return "Brain Capture failed with status \(statusCode): \(message)"
        }
    }
}

final class BrainCaptureService {
    static let defaultSystemPrompt = """
You organize a user's voice capture for a local Obsidian knowledge base.

Return one JSON object and nothing else. The JSON must exactly match this shape:
{
  "type": "task|reminder|archive|note|idea|decision",
  "title": "short clear title",
  "summary": "clean factual summary in the user's voice",
  "project": "project name or null",
  "folder_path": "one of the default folders, a durable custom folder, or null",
  "tags": ["short lowercase tags"],
  "due_date": "YYYY-MM-DD or null",
  "source_note": "why the user wants to keep the source, or null"
}

Classification:
- task: an action the user needs to do.
- reminder: a future prompt or follow-up, especially waiting for another person.
- archive: a page, article, video, document, thread, or on-screen reference the user wants to keep. Archive items belong in Library.
- idea: a possible future approach or concept.
- decision: a choice that was made, including its reason.
- note: everything else worth keeping. Uncertain notes belong in Inbox.

Default folders:
- task and reminder → Tasks
- archive → Library
- idea → Ideas
- decision → Decisions
- note → Inbox

Folder rules:
- Set folder_path to one of the default folders whenever it fits.
- You may propose a new top-level folder or a two-level path only when the capture clearly belongs to a durable category the user explicitly named or clearly established, such as "Projects/Mindtickle", "People/Atul", or "Learning/AI".
- Do not create categories from weak page context, window titles, or a one-off topic. When uncertain, use Inbox.
- Keep custom paths short, human-readable, Title Case, and at most two levels. Never use a catch-all folder such as Misc, Other, or Uncategorized.

Rules:
- Preserve the user's meaning. Do not invent people, projects, links, dates, or actions.
- Titles must be short, natural, human-readable phrases. Never include a timestamp, URL, app name, or filename-style slug in a title.
- Set due_date only when the user explicitly gives a date or unambiguous relative date. Resolve relative dates from CURRENT_DATE.
- project is optional. Do not guess a project from weak context.
- Use no more than five tags. Tags must be concise, lowercase, and use hyphens rather than spaces.
- For archive items, source_note should explain why it is useful when the user said why.
"""

    private struct CompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]
    }

    private let apiKey: String
    private let baseURL: String
    private let model: String
    private let timeout: TimeInterval

    init(
        apiKey: String,
        baseURL: String,
        model: String,
        timeout: TimeInterval = 20
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timeout = timeout
    }

    func organize(transcript: String, context: AppContext, now: Date = Date()) async throws -> BrainCaptureDraft {
        guard !apiKey.isEmpty else {
            throw BrainCaptureError.missingAPIKey
        }
        guard let endpoint = URL(string: "\(baseURL)/chat/completions") else {
            throw BrainCaptureError.invalidResponse("Invalid API base URL")
        }

        let timestamp = ISO8601DateFormatter().string(from: now)
        let userPrompt = """
CURRENT_DATE: \(timestamp)
APP: \(context.appName ?? "Unknown")
WINDOW: \(context.windowTitle ?? "Unknown")
ACTIVITY: \(context.contextSummary)
SELECTED_TEXT: \(context.selectedText ?? "None")

VOICE_CAPTURE:
\(transcript)
"""

        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": Self.defaultSystemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await LLMAPITransport.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw BrainCaptureError.invalidResponse("No HTTP response")
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw BrainCaptureError.requestFailed(httpResponse.statusCode, message)
        }

        let completion = try JSONDecoder().decode(CompletionResponse.self, from: data)
        guard let content = completion.choices.first?.message.content,
              let draftData = content.data(using: .utf8) else {
            throw BrainCaptureError.invalidResponse("The model did not return JSON content")
        }

        do {
            return try JSONDecoder().decode(BrainCaptureDraft.self, from: draftData)
                .normalized(fallbackTranscript: transcript)
        } catch {
            throw BrainCaptureError.invalidResponse(error.localizedDescription)
        }
    }
}
