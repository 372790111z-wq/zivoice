import Foundation
import CryptoKit

struct PendingMail {
    static let redirect="com.zivoice.desktop://auth/complete"
    let email:String
    let recovery:Bool
    let created=Date()
    let verifier=UUID().uuidString+UUID().uuidString
    var challenge:String {
        Data(SHA256.hash(data:Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
            .replacingOccurrences(of:"=",with:"")
    }
    func code(_ url:URL)->String? {
        guard Date().timeIntervalSince(created)<3600,
              url.absoluteString.hasPrefix(Self.redirect+"?"),url.fragment==nil,
              let fields=URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems else{return nil}
        let codes=fields.filter{$0.name=="code"}
        guard codes.count==1,let code=codes.first?.value,(1...512).contains(code.utf8.count) else{return nil}
        return code
    }
}

struct DeviceReport:Codable {
    var words:Bool,style:Bool,paused:Bool
    var items:Int?,changes:Int?,issues:Int?
}
struct SyncDevice:Codable {
    var id:UUID
    var name:String
    var current:Bool
    var seen:Double
    var model:String?
    var report:DeviceReport?
}
struct SyncReply:Codable {
    let user:UUID
    let revision:Int
    let devices:[SyncDevice]
    let unchanged:Bool
    let profile:SyncProfile?
    var epoch:UUID?,partner:UUID?,principal:UUID?
}
struct Login:Codable {
    struct User:Codable {let id:UUID;let email:String}
    var user:User
    var access_token:String
    var refresh_token:String
    var expires_at:Double
}
struct Project {
    let ref:String, key:String
    init?(ref:String,key:String){
        guard ref.range(of:"^[a-z0-9]{20}$",options:.regularExpression) != nil,
              key.range(of:"^sb_publishable_[a-zA-Z0-9_-]{16,160}$",options:.regularExpression) != nil else{return nil}
        self.ref=ref; self.key=key
    }
    static var configured:Project? {
        guard ZiVoicePaths.validationRoot==nil,!ZiVoicePaths.isPreviewBuild,
              let r=Bundle.main.infoDictionary?["ZVProject"] as? String,
              let k=Bundle.main.infoDictionary?["ZVPublicKey"] as? String else{return nil}
        return Project(ref:r,key:k)
    }
}
final class SyncNoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping(URLRequest?)->Void){
        completionHandler(nil)
    }
}
enum SyncFailure:Error {case retryLogin, stale, offline}
protocol AccountTransport {
    func request(_ route:String,_ body:[String:Any],_ bearer:String?) async throws ->Data
}
struct SupabaseTransport:AccountTransport {
    let project:Project
    private static let session:URLSession = {
        let cfg=URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies=false;cfg.urlCache=nil;cfg.urlCredentialStorage=nil
        cfg.timeoutIntervalForRequest=12;cfg.timeoutIntervalForResource=25
        return URLSession(configuration:cfg,delegate:SyncNoRedirect(),delegateQueue:nil)
    }()
    func request(_ route:String,_ body:[String:Any],_ bearer:String?)async throws->Data {
        guard let url=URL(string:"https://\(project.ref).supabase.co/"+route) else{throw ProfileMerge.invalid}
        var req=URLRequest(url:url)
        if route=="auth/v1/settings" || route.hasPrefix("auth/v1/user/identities/authorize?") {
            req.httpMethod="GET"
        } else if route.hasPrefix("auth/v1/user/identities/") {
            req.httpMethod="DELETE"
        } else if route=="auth/v1/user" {
            req.httpMethod=body.isEmpty ? "GET":"PUT"
        } else {req.httpMethod="POST"}
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.setValue(project.key,forHTTPHeaderField:"apikey")
        if let bearer {req.setValue("Bearer "+bearer,forHTTPHeaderField:"Authorization")}
        if req.httpMethod=="POST" || req.httpMethod=="PUT" {
            req.httpBody=try JSONSerialization.data(withJSONObject:body)
        }
        guard (req.httpBody?.count ?? 0)<6_000_000 else{throw ZiError("同步数据超过单次上限，已保留在本机。")}
        let (data,response)=try await Self.session.data(for:req)
        guard let http=response as? HTTPURLResponse, data.count<(route=="rest/v1/rpc/zv_pair" ? 22_000_000:8_000_000) else{throw ProfileMerge.invalid}
        if http.statusCode>=400,route.hasPrefix("auth/"),
           let result=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let kind=result["error_code"] as? String ?? result["code"] as? String {
            switch kind {
            case "identity_already_exists","email_exists":throw ZiError("该身份已属于其他账户，无法绑定。两个账户的资料保持独立。")
            case "manual_linking_disabled":throw ZiError("尚未启用账户绑定。")
            case "single_identity_not_deletable":throw ZiError("请至少保留一种登录方式。")
            case "provider_disabled":throw ZiError("该登录方式暂未开放。")
            default:break
            }
        }
        switch http.statusCode {
        case 200..<300:return data
        case 409:throw SyncFailure.stale
        case 429:throw ZiError("请求过于频繁，请稍后再试。")
        case 401,403:throw SyncFailure.retryLogin
        case 500...599:throw SyncFailure.offline
        default:
            if http.statusCode==422 && body["op"] as? String=="rename" {throw ZiError("名称重复，请换一个名称。")}
            if http.statusCode==400 || http.statusCode==422 {
                let code=(try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["error_code"] as? String
                if code=="email_address_not_authorized" {throw ZiError("当前限项目团队邮箱注册，请使用 Supabase 组织成员邮箱。")}
            }
            if route.contains("refresh_token") {throw SyncFailure.retryLogin}
            throw ZiError(route.hasPrefix("auth/") ? "请核对邮箱、密码或验证码，确认邮箱已验证。":"同步请求未完成，本机数据已保留。")
        }
    }
}
struct SyncAPI {
    let transport:AccountTransport
    let device:String
    var installation:UUID? = nil
    var report:DeviceReport? = nil
    var pairEpoch:UUID?
    static var mac:String {
        var size=0
        guard sysctlbyname("machdep.cpu.brand_string",nil,&size,nil,0)==0,size>0 else{return "Mac"}
        var bytes=[CChar](repeating:0,count:size)
        guard sysctlbyname("machdep.cpu.brand_string",&bytes,&size,nil,0)==0 else{return "Mac"}
        let label=String(cString:bytes)
        guard let range=label.range(of:#"\bM[0-9]{1,2}\b"#,options:.regularExpression) else{return "Mac"}
        return "Mac "+label[range]
    }
    func auth(_ action:String,email:String,password:String,mail:PendingMail?)async throws->Login?{
        let address=email.trimmingCharacters(in:.whitespacesAndNewlines)
        guard address.utf8.count<=254,address.contains("@"),password.utf8.count<=512 else{throw ZiError("请检查邮箱或密码。")}
        var form=["email":address]
        var endpoint:String
        switch action {
        case "login","signup":
            guard !password.isEmpty,action=="login" || password.count>=8 else{throw ZiError("注册密码至少 8 位。")}
            form["password"]=password;endpoint=action=="login" ? "token?grant_type=password":"signup"
        case "recover":endpoint="recover"
        default:throw ProfileMerge.invalid
        }
        if let mail {
            endpoint+="?redirect_to=com.zivoice.desktop%3A%2F%2Fauth%2Fcomplete"
            form["code_challenge"]=mail.challenge;form["code_challenge_method"]="s256"
        }
        let data=try await transport.request("auth/v1/"+endpoint,form,nil)
        if action=="recover"{return nil}
        if action=="signup",let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],object["access_token"]==nil{return nil}
        return try JSONDecoder().decode(Login.self,from:data)
    }
    func redeem(_ pending:PendingMail,code:String)async throws->Login {
        let data=try await transport.request("auth/v1/token?grant_type=pkce",["auth_code":code,"code_verifier":pending.verifier],nil)
        let login=try JSONDecoder().decode(Login.self,from:data)
        guard login.user.email.lowercased()==pending.email.lowercased() else{throw SyncFailure.retryLogin}
        return login
    }
    func updatePassword(_ password:String,login:Login)async throws {
        guard password.count>=8,password.utf8.count<=512 else{throw ZiError("新密码至少 8 位。")}
        _=try await transport.request("auth/v1/user",["password":password],login.access_token)
    }
    func refresh(_ session:Login)async throws->Login{
        let data=try await transport.request("auth/v1/token?grant_type=refresh_token",["refresh_token":session.refresh_token],nil)
        let refreshed=try JSONDecoder().decode(Login.self,from:data)
        guard session.user.id==refreshed.user.id else{throw SyncFailure.retryLogin}
        return refreshed
    }
    func exchange(_ session:Login,scope:SyncScope,expected:Int?=nil,patch:SyncProfile?=nil,target:UUID?=nil,rename:String?=nil)async throws->SyncReply{
        var body:[String:Any]=["op":target != nil ? "remove":patch==nil ? "read":"write","device":device,
                              "scopes":(scope.words ? ["words"]:[])+(scope.style ? ["style"]:[])]
        if let installation {
            body["installation_id"]=installation.uuidString
            if let rename {body["op"]="rename";body["new_name"]=rename}
            if let report {body["report"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(report))}
        }else if rename != nil {throw ProfileMerge.invalid}
        if let expected {body["expected"]=expected}
        if let target {body["target"]=target.uuidString}
        if let patch {
            let encoder=JSONEncoder()
            var changes=[String:Any]()
            if scope.words {changes["words"]=try JSONSerialization.jsonObject(with:encoder.encode(patch.words))}
            if scope.style {
                changes["habits"]=try JSONSerialization.jsonObject(with:encoder.encode(patch.habits))
                changes["edits"]=try JSONSerialization.jsonObject(with:encoder.encode(patch.edits))
            }
            body["patch"]=changes
        }
        if let pairEpoch {body["epoch"]=pairEpoch.uuidString}
        let data=try await transport.request(installation==nil ? "rest/v1/rpc/zv_exchange_v1":"rest/v1/rpc/zv_exchange_v3",body,session.access_token)
        let result=try JSONDecoder().decode(SyncReply.self,from:data)
        guard result.user==session.user.id,result.revision>=0,result.devices.filter(\.current).count==1 else {throw SyncFailure.retryLogin}
        return result
    }
}
