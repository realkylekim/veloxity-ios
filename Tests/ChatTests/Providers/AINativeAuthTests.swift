import Foundation
import Security
import XCTest
@testable import Veloxity

final class AINativeAuthTests:XCTestCase {
    func testAWSExamples() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from:"2013-05-24T00:00:00Z"))
        let example = AISecret(key:"wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",user:"AKIAIOSFODNN7EXAMPLE")
        let cases = [
            ("/test.txt","f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"),
            ("/?lifecycle","fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543"),
            ("/?prefix=J&max-keys=2","34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")
        ]
        for (path,signature) in cases {
            var req = URLRequest(url:try XCTUnwrap(URL(string:"https://examplebucket.s3.amazonaws.com"+path)))
            if path == "/test.txt" { req.setValue("bytes=0-9",forHTTPHeaderField:"Range") }
            try AISigner.aws(&req,example,region:"us-east-1",service:"s3",date:date)
            XCTAssertTrue(req.value(forHTTPHeaderField:"Authorization")?.hasSuffix("Signature="+signature) == true)
        }
    }

    func testPKCEStateRefreshAndHook() async throws {
        XCTAssertEqual(AIOAuthFlow.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),"E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let server = try AINativeLoopback([{ req,_ in
            XCTAssertEqual(req.path,"/token")
            XCTAssertNil(req.headers["authorization"])
            XCTAssertNil(req.headers["x-private"])
            XCTAssertEqual(req.form["code"],"abc+def")
            XCTAssertEqual(req.form["client_id"],"test")
            XCTAssertEqual(req.form["grant_type"],"authorization_code")
            XCTAssertGreaterThanOrEqual(req.form["code_verifier"]?.count ?? 0,43)
            return .json(["access_token":"initial","refresh_token":"refresh-1","expires_in":1])
        },{ req,_ in
            XCTAssertEqual(req.form["grant_type"],"refresh_token")
            XCTAssertEqual(req.form["refresh_token"],"refresh-1")
            return .json(["access_token":"fresh","expires_in":7200])
        }])
        defer { server.close() }
        let config = AIOAuth(authorize:server.base+"/authorize",token:server.base+"/token",client:"test",scopes:["a","b"],redirect:"example://return",audience:nil,device:nil)
        let flow = AIOAuthFlow(config)
        var line = server.line(.gemini,.oauth(config))
        line.secret.headers = ["x-private":"private"]
        let auth = try flow.begin()
        let items = URLComponents(url:auth.url,resolvingAgainstBaseURL:false)?.queryItems
        XCTAssertEqual(items?.first { $0.name == "code_challenge" }?.value,AIOAuthFlow.challenge(auth.verifier))
        for callback in ["example://return?code=z&state=bad","example://different?code=z&state="+auth.state] {
            do { _ = try await flow.exchange(XCTUnwrap(URL(string:callback)),auth,line); XCTFail() }
            catch let fault as AIFault { XCTAssertEqual(fault.kind,.credentials) }
        }
        let callback = try XCTUnwrap(URL(string:"example://return?code=abc%2Bdef&state="+auth.state))
        line.secret = try await flow.exchange(callback,auth,line)
        let req = try AINative.request(line,"resource")
        let hooked = try await AISigner.sign(req,line,refresh:{ _ in AISecret(key:"hook") })
        XCTAssertEqual(hooked.value(forHTTPHeaderField:"Authorization"),"Bearer hook")
        let next = try await flow.refresh(line)
        XCTAssertEqual(next.refresh,"refresh-1")
        line.secret = next
        let signed = try await AISigner.sign(req,line)
        XCTAssertEqual(signed.value(forHTTPHeaderField:"Authorization"),"Bearer fresh")
    }

    func testDeviceAuthorization() async throws {
        let server = try AINativeLoopback([{ req,_ in
            XCTAssertEqual(req.path,"/device")
            XCTAssertEqual(req.form["client_id"],"client")
            return .json(["device_code":"device","user_code":"display","verification_uri":"https://example.invalid/verify","expires_in":30,"interval":1])
        },{ req,_ in
            XCTAssertEqual(req.form["device_code"],"device")
            XCTAssertEqual(req.form["grant_type"],"urn:ietf:params:oauth:grant-type:device_code")
            return .json(["access_token":"received"])
        }])
        defer { server.close() }
        let flow = AIOAuthFlow(AIOAuth(authorize:"",token:server.base+"/token",client:"client",redirect:"",audience:nil,device:server.base+"/device"))
        let line = server.line()
        let device = try await flow.device(line)
        XCTAssertEqual(device.userCode,"display")
        let result = try await flow.poll(device,line)
        XCTAssertEqual(result.key,"received")
    }

    func testOriginsAndRedaction() async throws {
        let server = try AINativeLoopback([{ req,_ in
            XCTAssertEqual(req.headers["authorization"],"Bearer fixture")
            return AINativeReply(Data(),status:302,extra:"Location: http://127.0.0.1:1/untrusted\r\n")
        }])
        defer { server.close() }
        var line = server.line()
        let request = try AINative.request(line,"test")
        do { _ = try await AINative.send(request,line); XCTFail() }
        catch let f as AIFault { XCTAssertEqual(f.status,302) }
        line.secret.headers = ["X-Second":"fixture"]
        let other = URLRequest(url:try XCTUnwrap(URL(string:"https://example.invalid/path")))
        for auth in [AIAuth.none,.bearer,.query(name:"key"),.header(name:"X-Key",prefix:""),.basic,.aws,.google] {
            line.provider.auth = auth
            let preview = try AISigner.preview(request,line)
            XCTAssertFalse(preview.url?.absoluteString.contains("fixture") ?? true)
            XCTAssertFalse((preview.allHTTPHeaderFields ?? [:]).values.contains { $0.contains("fixture") })
            do { _ = try await AISigner.sign(other,line); XCTFail() }
            catch let fault as AIFault { XCTAssertEqual(fault.kind,.notAllowed) }
        }
        let (_,cdn) = try AINative.external("https://cdn.replicate.delivery/item",line,hosts:["replicate.delivery"])
        XCTAssertEqual(cdn.provider.auth,.none)
        XCTAssertTrue(cdn.secret.headers.isEmpty)
        XCTAssertThrowsError(try AINative.external("https://badreplicate.delivery/path",line,hosts:["replicate.delivery"]))
    }

    func testGoogleSignature() async throws {
        let attrs = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeySizeInBits:2048] as CFDictionary
        let privateKey = try XCTUnwrap(SecKeyCreateRandomKey(attrs,nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(privateKey))
        let data = try XCTUnwrap(SecKeyCopyExternalRepresentation(privateKey,nil)) as Data
        let pem = "-----BEGIN RSA PRIVATE KEY-----\n"+data.base64EncodedString()+"\n-----END RSA PRIVATE KEY-----"
        let value = try await AISigner.googleTokens.jwt("test@example.invalid",pem,nil,Date())
        let parts = value.components(separatedBy:".")
        XCTAssertEqual(parts.count,3)
        var raw = parts[2].replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        while raw.count % 4 != 0 { raw.append("=") }
        let signature = try XCTUnwrap(Data(base64Encoded:raw))
        let payload = Data(parts.prefix(2).joined(separator:".").utf8)
        XCTAssertTrue(SecKeyVerifySignature(publicKey,.rsaSignatureMessagePKCS1v15SHA256,payload as CFData,signature as CFData,nil))
    }
}
