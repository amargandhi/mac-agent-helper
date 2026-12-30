import HelperCore

@MainActor enum AgentFilesText {
    static func failure(_ error: Error) -> Failure {
        guard let fault = error as? AgentFileFault else { return SettingsStore.failure(error) }
        let file = fault.file
        return switch fault.kind {
        case .fileEdited: Failure(.failed, SettingsWords.fileEdited(file))
        case .lineChanged: Failure(.failed, SettingsWords.lineChanged(ShortPath.of(file)))
        case .cantRead: Failure(.failed, SettingsWords.cantRead(file))
        case .agentFilesMissing: Failure(.notFound, SettingsWords.agentFilesMissing)
        case .badSnippet: Failure(.failed, SettingsWords.agentFilesMissing)
        case .fileBusy: Failure(.failed, SettingsWords.fileBusy(file))
        case .fileBusyKept: Failure(.failed, SettingsWords.fileBusyKept(file))
        case .copyDiffers: Failure(.failed, SettingsWords.copyDiffers(file))
        case .cantWrite: Failure(.failed, SettingsWords.cantWrite(file))
        case .writeDiffers: Failure(.unconfirmed, SettingsWords.writeDiffers(file))
        case .badJSON: Failure(.failed, SettingsWords.badJSON)
        case .oddHooks: Failure(.failed, SettingsWords.oddHooks)
        }
    }
}
