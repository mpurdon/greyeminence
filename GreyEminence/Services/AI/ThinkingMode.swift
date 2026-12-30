import Foundation

/// How to ask a model not to think before it answers.
///
/// The analysis prompts ask for a fixed JSON schema, not open-ended
/// reasoning, and thinking shares `max_tokens` with the answer: on a long
/// transcript Sonnet 5 once spent its whole 8192-token budget thinking and
/// returned no text at all, so analysis failed outright. So the app asks for
/// none — but each generation takes that request differently, and rejects the
/// others' form with a 400:
///
/// - up to Sonnet 5, Opus 5 and Haiku 5.5: `disabled`
/// - Sonnet 5.5: `between_tools`
/// - Opus 5.5 and later: can't be turned off, only turned down
enum ThinkingMode: Equatable, Sendable {
    case disabled
    case betweenTools
    /// Leave `thinking` out and ask for low effort instead.
    case lowEffort

    var thinking: ThinkingConfig? {
        switch self {
        case .disabled: ThinkingConfig(type: "disabled")
        case .betweenTools: ThinkingConfig(type: "between_tools")
        case .lowEffort: nil
        }
    }

    var outputConfig: OutputConfig? {
        self == .lowEffort ? OutputConfig(effort: "low") : nil
    }

    /// Callers size `maxTokens` for the answer alone. When the model thinks
    /// regardless, that comes out of the same limit, so add room for it. It's
    /// a ceiling: unused tokens aren't billed.
    func maxTokens(forAnswer answer: Int) -> Int {
        self == .lowEffort ? answer + 16_000 : answer
    }

    /// The mode to try after a model turned this one down, or nil when the
    /// error is about something else.
    func next(afterRejection message: String) -> ThinkingMode? {
        let text = message.lowercased()
        guard self != .lowEffort, text.contains("thinking") else { return nil }
        // "To turn thinking off on this model, send … between_tools"
        if self == .disabled, text.contains("turn thinking off"), text.contains("between_tools") {
            return .betweenTools
        }
        return text.contains("not supported for this model") ? .lowEffort : nil
    }
}

struct ThinkingConfig: Encodable, Equatable {
    let type: String
}

struct OutputConfig: Encodable, Equatable {
    let effort: String
}

/// Finds and remembers which mode each model accepts.
///
/// Learned from the model's answer rather than looked up by name, because on
/// Bedrock the name isn't known: requests go to inference-profile ARNs that
/// say nothing about the model behind them, and have been re-pointed at newer
/// ones without notice. A wrong guess costs one rejected, unbilled request
/// per launch.
enum ThinkingNegotiator {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var accepted: [String: ThinkingMode] = [:]

    static func mode(for model: String) -> ThinkingMode {
        lock.withLock { accepted[model] } ?? .disabled
    }

    private static func remember(_ mode: ThinkingMode, for model: String) {
        lock.withLock { accepted[model] = mode }
    }

    /// Run `attempt`, moving to the next mode each time the model rejects the
    /// current one. `rejection` picks out the message of a 400 and returns nil
    /// for every other error, which is rethrown untouched.
    static func run<T: Sendable>(
        model: String,
        rejection: (Error) -> String?,
        attempt: (ThinkingMode) async throws -> T
    ) async throws -> T {
        var mode = mode(for: model)
        while true {
            do {
                let result = try await attempt(mode)
                remember(mode, for: model)
                return result
            } catch {
                // Terminates: every step moves forward and `lowEffort` has no next.
                guard let message = rejection(error),
                      let next = mode.next(afterRejection: message) else { throw error }
                LogManager.send("\(model) doesn't take thinking mode \(mode) — using \(next)", category: .ai)
                mode = next
                remember(mode, for: model)
            }
        }
    }
}
