import CleanerCore
import Foundation
import IdentityLookup

final class MessageFilterExtension: ILMessageFilterExtension, ILMessageFilterQueryHandling {
    func handle(_ queryRequest: ILMessageFilterQueryRequest, context: ILMessageFilterExtensionContext,
                completion: @escaping @Sendable (ILMessageFilterQueryResponse) -> Void) {
        let response = ILMessageFilterQueryResponse()
        let decision = classify(sender: queryRequest.sender, body: queryRequest.messageBody)
        switch decision {
        case .allow: response.action = .allow
        case .junk: response.action = .junk
        }
        completion(response)
    }

    private func classify(sender: String?, body: String?) -> MessageFilter.Decision {
        let plugin = Bundle.main
        let appURL = plugin.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let key = SMSChannel.groupKey
        guard let id = plugin.bundleIdentifier,
              let channel = SMSChannel(appGroup: Bundle(url: appURL)?.infoDictionary?[key] as? String,
                                       extensionGroup: plugin.infoDictionary?[key] as? String,
                                       extensionID: id, appURL: appURL),
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: channel.group)
        else { return .allow }

        let data = try? Data(contentsOf: channel.file(in: root), options: .mappedIfSafe)
        return SMSRules.classify(data, scope: channel.scope, sender: sender, body: body)
    }
}
