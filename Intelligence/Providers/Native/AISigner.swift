import Foundation
import CryptoKit
import Security

enum AISigner {
    typealias Refresh = @Sendable (AILine) async throws -> AISecret
    static let googleTokens = AINativeGoogleTokens()

    static func header(_ key:String,_ value:String,_ req:inout URLRequest) throws {
        guard !key.isEmpty, key.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 58 }),
              !["host","content-length","transfer-encoding","proxy-authorization"].contains(key.lowercased()),
              !value.contains(where:\.isNewline), !value.utf8.contains(0) else { throw AINative.denied }
        req.setValue(value,forHTTPHeaderField:key)
    }

    static func sign(_ request:URLRequest,_ line:AILine,refresh:Refresh? = nil,now:Date = Date()) async throws -> URLRequest {
        guard AINative.same(request.url,line.provider.base) else { throw AINative.denied }
        var secret = line.secret
        do {
            switch line.provider.auth {
            case .oauth(let config):
                if secret.key.isEmpty || (secret.expires?.timeIntervalSince(now) ?? 600) <= 60 {
                    if let refresh { secret = try await refresh(line) }
                    else { secret = try await AIOAuthFlow(config).refresh(line) }
                }
            case .google: secret.key = try await googleTokens.token(line,now)
            default: break
            }
            return try apply(request,line.provider,secret,now,false)
        } catch { throw AINative.fault(error) }
    }

    static func preview(_ req:URLRequest,_ line:AILine) throws -> URLRequest {
        try apply(req,line.provider,line.secret,Date(),true)
    }

    private static func apply(_ request:URLRequest,_ p:AIProvider,_ secret:AISecret,_ now:Date,_ mask:Bool) throws -> URLRequest {
        guard AINative.same(request.url,p.base) else { throw AINative.denied }
        var req = request
        req.httpShouldHandleCookies = false
        let dots = "••••"
        let key = mask ? dots : secret.key
        for (name,value) in secret.headers { try header(name,mask ? dots : value,&req) }
        let auth = "Authorization"
        switch p.auth {
        case .none: return req
        case .basic:
            let value = mask ? dots : Data((secret.user+":"+key).utf8).base64EncodedString()
            try header(auth,"Basic "+value,&req)
        case .bearer,.oauth,.google: try header(auth,"Bearer "+key,&req)
        case let .header(name,prefix): try header(name,prefix+key,&req)
        case let .query(name):
            guard let url = req.url, var c = URLComponents(url:url,resolvingAgainstBaseURL:false) else { throw AINative.denied }
            var items = (c.queryItems ?? []).filter { $0.name != name }
            items.append(URLQueryItem(name:name,value:key))
            c.queryItems = items
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
            guard let newURL = c.url else { throw AINative.denied }
            req.url = newURL
        case .aws:
            if mask {
                try header(auth,"AWS4-HMAC-SHA256 "+dots,&req)
                if !secret.extra.isEmpty { try header("X-Amz-Security-Token",dots,&req) }
            } else {
                try aws(&req,secret,region:AINative.required(p.place["region"]),service:p.place["signingService"] ?? "bedrock",date:now)
            }
        }
        guard !key.isEmpty else { throw AIFault(.credentials,"Missing credentials.") }
        return req
    }

    private static func hex(_ bytes:some Sequence<UInt8>) -> String { bytes.map { String(format:"%02x",$0) }.joined() }
    private static func mac(_ key:Data,_ text:String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for:Data(text.utf8),using:SymmetricKey(data:key)))
    }

    static func aws(_ req:inout URLRequest,_ secret:AISecret,region:String,service:String,date:Date) throws {
        guard let url = req.url, let c = URLComponents(url:url,resolvingAgainstBaseURL:false), let host = c.host,
              !secret.user.isEmpty, !secret.key.isEmpty else { throw AIFault(.credentials,"Missing AWS credentials.") }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT:0)
        fmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = fmt.string(from:date), day = String(stamp.prefix(8))
        let hash = hex(SHA256.hash(data:req.httpBody ?? Data()))
        req.setValue(stamp,forHTTPHeaderField:"X-Amz-Date")
        req.setValue(hash,forHTTPHeaderField:"X-Amz-Content-Sha256")
        if !secret.extra.isEmpty { try header("X-Amz-Security-Token",secret.extra,&req) }
        var headers = ["host":host.lowercased()+(c.port.map { ":\($0)" } ?? "")]
        for (name,value) in req.allHTTPHeaderFields ?? [:] {
            let k = name.lowercased()
            if ["authorization","connection","user-agent","accept-encoding","host","content-length"].contains(k) { continue }
            headers[k] = value.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        }
        let names = headers.keys.sorted(), signed = names.joined(separator:";")
        let canonical = names.map { $0+":"+(headers[$0] ?? "")+"\n" }.joined()
        let query = (c.queryItems ?? []).map { AINative.escape($0.name)+"="+AINative.escape($0.value ?? "") }.sorted().joined(separator:"&")
        let raw = c.percentEncodedPath.isEmpty ? "/" : c.percentEncodedPath
        let path = service == "s3" ? raw : raw.components(separatedBy:"/").map(AINative.escape).joined(separator:"/")
        let material = [req.httpMethod ?? "GET",path,query,canonical,signed,hash].joined(separator:"\n")
        let scope = [day,region,service,"aws4_request"]
        let key = scope.reduce(Data(("AWS4"+secret.key).utf8),mac)
        let suffix = scope.joined(separator:"/")
        let value = ["AWS4-HMAC-SHA256",stamp,suffix,hex(SHA256.hash(data:Data(material.utf8)))].joined(separator:"\n")
        try header("Authorization","AWS4-HMAC-SHA256 Credential=\(secret.user)/\(suffix), SignedHeaders=\(signed), Signature=\(hex(mac(key,value)))",&req)
    }

    static func base64(_ data:Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
}

actor AINativeGoogleTokens {
    private var cache = [Data:AISecret]()
    private let endpoint = "https://oauth2.googleapis.com/token"
    private let invalid = AIFault(.credentials,"Invalid Google service account.")

    func token(_ line:AILine,_ now:Date) async throws -> String {
        let id = Data(SHA256.hash(data:Data((line.provider.id.uuidString+line.secret.key).utf8)))
        if let value = cache[id], let expiry = value.expires, expiry.timeIntervalSince(now) > 60 { return value.key }
        guard let json = AIJSON(line.secret.key), let email = json["client_email"]?.text,
              let pem = json["private_key"]?.text else { throw invalid }
        let assertion = try jwt(email,pem,json["private_key_id"]?.text,now)
        let response = try await AIOAuthFlow.post(endpoint,["grant_type":"urn:ietf:params:oauth:grant-type:jwt-bearer","assertion":assertion],line)
        let value = try AIOAuthFlow.tokens(response,AISecret())
        if cache.count >= 64 { cache.removeAll() }
        cache[id] = value
        return value.key
    }

    func jwt(_ email:String,_ pem:String,_ kid:String?,_ date:Date) throws -> String {
        let raw = pem.components(separatedBy:.newlines).filter { !$0.hasPrefix("-----") }.joined()
        guard var der = Data(base64Encoded:raw) else { throw invalid }
        if pem.contains("BEGIN PRIVATE KEY") {
            var index = 0
            func read(_ tag:UInt8) throws -> Data {
                guard index+2 <= der.count, der[index] == tag else { throw invalid }
                var n = Int(der[index+1])
                index += 2
                if n >= 128 {
                    let count = n-128
                    guard (1...4).contains(count), index+count <= der.count else { throw invalid }
                    n = der[index..<index+count].reduce(0) { $0*256+Int($1) }
                    index += count
                }
                guard index+n <= der.count else { throw invalid }
                defer { index += n }
                return Data(der[index..<index+n])
            }
            der = try read(48)
            index = 0
            _ = try read(2)
            _ = try read(48)
            der = try read(4)
        }
        let attrs = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPrivate] as CFDictionary
        guard let key = SecKeyCreateWithData(der as CFData,attrs,nil) else { throw invalid }
        var header:AIJSON = ["alg":"RS256","typ":"JWT"]
        header["kid"] = kid.map(AIJSON.text)
        let start = Int(date.timeIntervalSince1970)
        let claims:AIJSON = ["iss":.text(email),"scope":"https://www.googleapis.com/auth/cloud-platform",
                             "aud":.text(endpoint),"iat":.int(start),"exp":.int(start+3600)]
        let base = AISigner.base64(header.data)+"."+AISigner.base64(claims.data)
        guard let signature = SecKeyCreateSignature(key,.rsaSignatureMessagePKCS1v15SHA256,Data(base.utf8) as CFData,nil) else { throw invalid }
        return base+"."+AISigner.base64(signature as Data)
    }
}
