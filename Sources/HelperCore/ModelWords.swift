import Foundation

/// What an agent reads when a question about models or room cannot be answered. Every line is Neon's. The three languages are in the project’s own notes: the helper and MacAgentHelper speak English.
public enum ChangeWords {
    public static let modelMissing = "No model was named. Add --model with the model name."
    public static let modelTooLong = "Model name is too long. Use 80 characters or fewer."
    public static let span = "Invalid period. Set --since and --against to 1 to 28 days, such as 7d."
    public static let notAvailable = "This helper cannot compare models yet. Try again when its history is ready."
    public static let modelUnknown = "No work for this model is in the history on this Mac. Check the name with MacAgentHelper usage --by model."
    public static let allMacs = "This comparison always covers all Macs together. Leave out --on and --mac."
    public static let busy = "Another comparison is running. Try again in a few seconds."
    public static let checkFailed = "The daily change check could not run. It runs again tomorrow."
}
public enum CapacityWords {
    /// By the name of the choice that is wrong.
    public static func wrong(_ name: String) -> String {
        switch name {
        case "provider": "--provider must be claude, codex or antigravity"
        case "kind": "--kind must be chat or agent"
        case "effort": "--effort must be low, medium, high, xhigh or max"
        case "speed": "--speed must be standard or fast"
        case "jobs": "--jobs must be a whole number from 1 to 10000"
        case "model": "Unknown model name; see MacAgentHelper usage --by model"
        case "account": "No account or multiple accounts match this name; see MacAgentHelper show limits"
        default: name
        }
    }
}
