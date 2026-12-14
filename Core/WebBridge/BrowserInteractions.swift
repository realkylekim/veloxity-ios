import AuthenticationServices
import UIKit

extension Data {
    init?(base64url:String) {
        var s = base64url.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        s += String(repeating:"=",count:(4-s.count%4)%4); self.init(base64Encoded:s)
    }
    var web64:String { base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
}

@MainActor
final class AccountAuthenticator:NSObject,ASAuthorizationControllerDelegate,ASAuthorizationControllerPresentationContextProviding {
    let window:UIWindow
    private var prfSalt:Data?,prfValue:Data?
    private var completion:CheckedContinuation<Object,Error>?
    private var controller:ASAuthorizationController?
    init(window:UIWindow) { self.window = window }
    func authorize(_ options:Object,securityKey:Bool) async throws -> Object {
        guard let raw = options["publicKey"] as? String, let wrapper = try JSONSerialization.jsonObject(with:Data(raw.utf8)) as? Object else { throw VaultFormat.invalid }
        let values = wrapper["publicKey"] as? Object ?? wrapper
        guard let encoded = values["challenge"] as? String,let challenge = Data(base64url:encoded) else { throw VaultFormat.invalid }
        let rp = (values["rpId"] as? String) ?? (values["rp"] as? Object)?["id"] as? String ?? "veloxity.si"
        guard ["dash.veloxity.si","chat.veloxity.si","veloxity.si","localhost"].contains(rp) else { throw VaultFormat.invalid }
        let platform = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier:rp)
        let external = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(relyingPartyIdentifier:rp)
        let request:ASAuthorizationRequest
        if options["ceremony"] as? String == "register" {
            guard let u = values["user"] as? Object,let name = u["name"] as? String,let value = u["id"] as? String,let id = Data(base64url:value) else { throw VaultFormat.invalid }
            if securityKey {
                let r = external.createCredentialRegistrationRequest(challenge:challenge,displayName:u["displayName"] as? String ?? name,name:name,userID:id)
                r.credentialParameters = (values["pubKeyCredParams"] as? [Object] ?? []).compactMap { item in
                    (item["alg"] as? Int).map{ASAuthorizationPublicKeyCredentialParameters(algorithm:ASCOSEAlgorithmIdentifier(rawValue:$0))}
                }; request = r
            } else { request = platform.createCredentialRegistrationRequest(challenge:challenge,name:name,userID:id) }
        } else {
            let ids = (values["allowCredentials"] as? [Object] ?? []).compactMap{ ($0["id"] as? String).flatMap(Data.init(base64url:)) }
            if securityKey {
                let r = external.createCredentialAssertionRequest(challenge:challenge)
                if #available(iOS 26.4,*),let prfSalt { r.prf = .inputValues(.saltInput1(prfSalt)) }
                r.allowedCredentials = ids.map{ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor(credentialID:$0,transports:[.usb,.nfc,.bluetooth])}; request = r
            } else {
                let r = platform.createCredentialAssertionRequest(challenge:challenge)
                r.allowedCredentials = ids.map{ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID:$0)}; request = r
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            completion = continuation; let c = ASAuthorizationController(authorizationRequests:[request]); controller = c
            c.delegate = self; c.presentationContextProvider = self; c.performRequests()
        }
    }
    func vaultSecret(_ status:Object,host:URL) async throws -> String {
        guard #available(iOS 26.4,*) else { throw ChatFault(status:0,message:"Security-key vaults require iOS 26.4 or newer.") }
        guard let slots = status["yubikeys"] as? [Object],slots.count >= 2,let rp = host.host else { throw VaultFormat.invalid }
        prfSalt = try VaultFormat.bytes(status["prfSalt"]); defer { prfValue = nil; prfSalt = nil }
        let allowed = try slots.map{ ["id":try VaultFormat.bytes($0["credentialId"]).web64,"type":"public-key"] }
        let args:Object = ["challenge":try VaultFormat.random(32).web64,"rpId":rp,"allowCredentials":allowed]
        let data = try JSONSerialization.data(withJSONObject:args)
        let response = try await authorize(["publicKey":String(decoding:data,as:UTF8.self)],securityKey:true)
        guard let raw = (response["rawId"] as? String).flatMap(Data.init(base64url:)),let matched = slots.first(where:{($0["credentialId"] as? String) == raw.base64EncodedString()}),let prfValue else { throw VaultFormat.invalid }
        let wrap = try VaultFormat.bytes(matched["wrap"]); guard prfValue.count == 32,wrap.count == 32 else { throw VaultFormat.invalid }
        return "yk:"+zip(prfValue,wrap).map{$0 ^ $1}.map{String(format:"%02x",$0)}.joined()
    }
    func presentationAnchor(for controller:ASAuthorizationController)->ASPresentationAnchor { window }
    func authorizationController(controller:ASAuthorizationController,didCompleteWithAuthorization authorization:ASAuthorization) {
        defer { completion = nil; self.controller = nil }
        if #available(iOS 26.4,*), let c = authorization.credential as? ASAuthorizationSecurityKeyPublicKeyCredentialAssertion,let key = c.prf?.first {
            prfValue = key.withUnsafeBytes{Data($0)}
        }
        let id:Data,response:Object
        if let c = authorization.credential as? ASAuthorizationPublicKeyCredentialAssertion {
            id = c.credentialID; response = ["clientDataJSON":c.rawClientDataJSON.web64,"authenticatorData":c.rawAuthenticatorData.web64,"signature":c.signature.web64,"userHandle":c.userID.web64]
        } else if let c = authorization.credential as? ASAuthorizationPublicKeyCredentialRegistration,let attestation = c.rawAttestationObject {
            id = c.credentialID; response = ["clientDataJSON":c.rawClientDataJSON.web64,"attestationObject":attestation.web64]
        } else { completion?.resume(throwing:VaultFormat.invalid); return }
        completion?.resume(returning:["id":id.web64,"rawId":id.web64,"type":"public-key","response":response,"clientExtensionResults":Object()])
    }
    func authorizationController(controller:ASAuthorizationController,didCompleteWithError error:Error) {
        completion?.resume(throwing:error); completion = nil; self.controller = nil
    }
}
