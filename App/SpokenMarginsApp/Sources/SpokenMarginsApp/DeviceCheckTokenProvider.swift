import DeviceCheck
import SessionKit

// Apple's DeviceCheck token for the share-link sender check (#1728). The token is short lived and names no one: the
// server passes it to Apple to read or set this iPhone's two bits, the strike ladder's step that survives a reinstall,
// and keeps nothing. It is made only when the server asks (`ShareLinkSenderCheck.check`). DeviceCheck needs no
// entitlement; the Simulator reports it unsupported, and the check then sends the empty body older builds sent.

#if SM_SHARE_LINK_CREATION

struct DeviceCheckTokenProvider: DeviceCheckTokenProviding {
    var isSupported: Bool { DCDevice.current.isSupported }

    func generateToken() async throws -> Data {
        // The same consent record as App Attest: the token is made only after the listener agreed to share links.
        guard ServerSendConsent.hasConsented(to: .shareLinks, repliesOffered: LinkReplies.offered) else { throw AppAttestFailure.needsConsent }
        return try await DCDevice.current.generateToken()
    }
}

#endif
