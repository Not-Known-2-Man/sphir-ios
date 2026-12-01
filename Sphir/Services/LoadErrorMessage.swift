//
//  LoadErrorMessage.swift
//  Sphir
//
//  Maps a failed view load to the message to show, or nil when nothing
//  should be shown (a superseded load is cancelled, not failed).
//

import Foundation

enum LoadErrorMessage {
    static func forLoad(_ error: Error) -> String? {
        if error is CancellationError { return nil }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
