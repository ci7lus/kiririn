import Foundation
import Testing

@testable import kiririn

@MainActor
struct PlaybackAudioSessionCoordinatorTests {
    @Test func releasesSessionOnlyAfterLastEngineStops() throws {
        let session = AudioSessionSpy()
        let coordinator = PlaybackAudioSessionCoordinator(session: session)
        let first = NSObject()
        let second = NSObject()

        try coordinator.activate(owner: first)
        try coordinator.activate(owner: first)
        try coordinator.activate(owner: second)
        try coordinator.release(owner: first)
        try coordinator.release(owner: first)
        #expect(session.deactivationCount == 0)

        try coordinator.release(owner: second)
        #expect(session.activationCount == 3)
        #expect(session.deactivationCount == 1)
    }

    @Test func protectsExternallyManagedPlaybackUntilItStops() throws {
        let session = AudioSessionSpy()
        let coordinator = PlaybackAudioSessionCoordinator(session: session)
        let kirino = NSObject()
        let vlc = NSObject()

        coordinator.retain(owner: vlc)
        try coordinator.activate(owner: kirino)
        try coordinator.release(owner: kirino)
        #expect(session.deactivationCount == 0)

        try coordinator.release(owner: vlc)
        #expect(session.deactivationCount == 1)
    }

    @Test func leavesExternallyManagedSessionAloneWithoutKirinoPlayback() throws {
        let session = AudioSessionSpy()
        let coordinator = PlaybackAudioSessionCoordinator(session: session)
        let vlc = NSObject()

        coordinator.retain(owner: vlc)
        try coordinator.release(owner: vlc)
        #expect(session.activationCount == 0)
        #expect(session.deactivationCount == 0)
    }

    @Test func failedActivationDoesNotRegisterAnOwner() throws {
        let session = AudioSessionSpy()
        let coordinator = PlaybackAudioSessionCoordinator(session: session)
        let first = NSObject()
        let failed = NSObject()

        try coordinator.activate(owner: first)
        session.failActivation = true
        #expect(throws: AudioSessionSpy.Failure.self) {
            try coordinator.activate(owner: failed)
        }
        try coordinator.release(owner: first)
        #expect(session.deactivationCount == 1)
    }
}

@MainActor
private final class AudioSessionSpy: PlaybackAudioSessionManaging {
    enum Failure: Error { case activation }

    var activationCount = 0
    var deactivationCount = 0
    var failActivation = false

    func activate() throws {
        activationCount += 1
        if failActivation { throw Failure.activation }
    }

    func deactivate() throws {
        deactivationCount += 1
    }
}
