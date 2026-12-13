import Carbon
import Foundation

enum FinderTrash {
    private static let handlerName = "recycle_app_at_path"
    static let scriptSource = """
        on recycle_app_at_path(appPath)
            set appItem to (POSIX file appPath) as alias
            with timeout of 60 seconds
                tell application id "com.apple.finder"
                    set movedItem to delete appItem
                    try
                        return URL of movedItem
                    end try
                end tell
            end timeout
            return POSIX path of appItem
        end recycle_app_at_path
        """

    static func requestAuthorization() throws {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        guard let address = finder.aeDesc else { throw RemovalError.finderMoveFailed(code: nil) }
        let result = AEDeterminePermissionToAutomateTarget(address, kAECoreSuite, kAEDelete, true)
        guard result == noErr else { throw error(for: Int(result)) }
    }

    @MainActor
    static func move(_ url: URL) throws -> URL? {
        guard let script = NSAppleScript(source: scriptSource) else {
            throw RemovalError.finderMoveFailed(code: nil)
        }
        var failure: NSDictionary?
        let reply = script.executeAppleEvent(call(for: url), error: &failure)
        if let failure {
            let number = (failure[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            throw error(for: number)
        }
        guard let returnedPath = reply.stringValue, !returnedPath.isEmpty else { return nil }
        if returnedPath.hasPrefix("/") {
            return URL(fileURLWithPath: returnedPath, isDirectory: true)
        }
        let destination = URL(string: returnedPath)
        return destination?.isFileURL == true ? destination : nil
    }

    static func call(for url: URL) -> NSAppleEventDescriptor {
        let arguments = NSAppleEventDescriptor.list()
        arguments.insert(NSAppleEventDescriptor(string: url.path), at: 1)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite), eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: handlerName), forKeyword: AEKeyword(keyASSubroutineName))
        event.setParam(arguments, forKeyword: keyDirectObject)
        return event
    }

    private static func error(for code: Int?) -> RemovalError {
        switch code {
        case Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent): .finderAutomationDenied
        case Int(userCanceledErr): .finderMoveCancelled
        default: .finderMoveFailed(code: code)
        }
    }
}
