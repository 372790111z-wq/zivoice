import AppKit
import AuthenticationServices
import Foundation

// A timeout, cancellation and browser reply can race. Only the first
// completion of the current attempt may resume its continuation.
struct AuthorizationAttempt {
    private var active:UUID?
    mutating func start()->UUID {
        let id=UUID()
        active=id
        return id
    }
    mutating func consume(_ id:UUID)->Bool {
        guard active==id else{return false}
        active=nil
        return true
    }
}

// Only the system authentication session sees the provider sign-in page.
// There is no web-view API for arbitrary destinations, tokens or callbacks.
@MainActor final class IdentityBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    weak var window: NSWindow?
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL,Error>?
    private var attempt=AuthorizationAttempt()
    private var timeout: Task<Void,Never>?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    func authorize(_ url:URL) async throws ->URL {
        guard session == nil, window?.isVisible == true else { throw ZiError("请在 ZiVoice 的账户页重新操作。") }
        let id=attempt.start()
        return try await withCheckedThrowingContinuation { reply in
            continuation=reply
            let browser=ASWebAuthenticationSession(url:url,callbackURLScheme:"com.zivoice.desktop") { [weak self] result,_ in
                Task { @MainActor in
                    self?.finish(id,result:result,message:"授权未完成。请重试或换用其他登录方式。")
                }
            }
            browser.presentationContextProvider=self
            browser.prefersEphemeralWebBrowserSession=true
            session=browser
            guard browser.start() else {
                finish(id,result:nil,message:"无法打开系统授权页，请稍后重试。")
                return
            }
            timeout=Task { [weak self] in
                try? await Task.sleep(nanoseconds:300_000_000_000)
                guard !Task.isCancelled else{return}
                self?.finish(id,result:nil,message:"授权已超时，请重试。")
            }
        }
    }
    private func finish(_ id:UUID,result:URL?,message:String) {
        guard let reply=continuation,attempt.consume(id) else{return}
        continuation=nil;timeout?.cancel();timeout=nil
        let browser=session;session=nil
        if let result {reply.resume(returning:result)}
        else {browser?.cancel();reply.resume(throwing:ZiError(message))}
    }
}

enum LoginMethod:String,CaseIterable,Codable {
    case google,github,email
    var title:String {
        switch self {case .google:return "Google";case .github:return "GitHub";case .email:return "邮箱"}
    }
    func permits(_ url:URL)->Bool {
        guard url.scheme=="https",url.user==nil,url.password==nil,url.port==nil,url.fragment==nil else{return false}
        switch self {
        case .google:return url.host=="accounts.google.com" && ["/o/oauth2/auth","/o/oauth2/v2/auth"].contains(url.path)
        case .github:return url.host=="github.com" && url.path=="/login/oauth/authorize"
        case .email:return false
        }
    }
}

struct IdentityList:Decodable {
    struct Identity:Decodable,Hashable {
        struct Info:Decodable,Hashable {let email:String?}
        let identity_id:UUID
        let provider:String
        let user_id:UUID
        let identity_data:Info?
    }
    let id:UUID
    let email:String
    let email_confirmed_at:String?
    let identities:[Identity]
    func entry(_ kind:LoginMethod)->Identity? {
        let matches=identities.filter{$0.provider==kind.rawValue && $0.user_id==id}
        return matches.count==1 ? matches.first:nil
    }
    var rows:[[String:String]] {
        LoginMethod.allCases.compactMap { kind in
            guard let identity=entry(kind) else{return nil}
            return ["method":kind.rawValue,"label":identity.identity_data?.email ?? kind.title]
        }
    }
}

extension SyncAPI {
    func identityList(_ login:Login)async throws->IdentityList {
        let data=try await transport.request("auth/v1/user",[:],login.access_token)
        let user=try JSONDecoder().decode(IdentityList.self,from:data)
        guard user.id==login.user.id,!user.email.isEmpty,
              user.identities.allSatisfy({$0.user_id==user.id}),
              !user.identities.isEmpty,
              Set(user.identities.map(\.provider)).count==user.identities.count,
              Set(user.identities.map(\.identity_id)).count==user.identities.count else {
            throw ZiError("账户信息不一致，已停止操作。")
        }
        return user
    }
    func remove(_ identity:IdentityList.Identity,login:Login)async throws {
        guard identity.user_id==login.user.id else{throw ProfileMerge.invalid}
        _=try await transport.request("auth/v1/user/identities/"+identity.identity_id.uuidString.lowercased(),[:],login.access_token)
    }
    func authorization(_ method:LoginMethod,project:String,proof:PendingMail,link:Login?)async throws->URL {
        guard method != .email,project.range(of:"^[a-z0-9]{20}$",options:.regularExpression) != nil else{throw ProfileMerge.invalid}
        var c=URLComponents()
        c.queryItems=[URLQueryItem(name:"provider",value:method.rawValue),
                      URLQueryItem(name:"redirect_to",value:PendingMail.redirect),
                      URLQueryItem(name:"code_challenge",value:proof.challenge),
                      URLQueryItem(name:"code_challenge_method",value:"s256")]
        if let link {
            c.queryItems?.append(URLQueryItem(name:"skip_http_redirect",value:"true"))
            let raw=try await transport.request("auth/v1/user/identities/authorize?"+(c.percentEncodedQuery ?? ""),[:],link.access_token)
            struct Destination:Decodable {let url:URL}
            let target=try JSONDecoder().decode(Destination.self,from:raw).url
            guard method.permits(target) else{throw ZiError("授权地址不匹配，已停止绑定。")}
            return target
        }
        c.scheme="https";c.host=project+".supabase.co";c.path="/auth/v1/authorize"
        guard let dest=c.url else{throw ProfileMerge.invalid}
        return dest
    }
    func isEnabled(_ provider:LoginMethod)async throws->Bool {
        struct Settings:Decodable {let external:[String:Bool]}
        let data=try await transport.request("auth/v1/settings",[:],nil)
        return try JSONDecoder().decode(Settings.self,from:data).external[provider.rawValue]==true
    }
    func completeAuthorization(_ callback:URL,proof:PendingMail,now:Date=Date())async throws->Login {
        guard (0..<300).contains(now.timeIntervalSince(proof.created)) else{throw ZiError("授权已过期。")}
        guard let parts=URLComponents(url:callback,resolvingAgainstBaseURL:false),
              parts.scheme=="com.zivoice.desktop",parts.host=="auth",parts.percentEncodedPath=="/complete",
              parts.user==nil,parts.password==nil,parts.port==nil,
              parts.fragment?.isEmpty != false else{throw ZiError("授权回调无效。")}
        let items=parts.queryItems ?? []
        if items.contains(where:{$0.name=="error" || $0.name=="error_code"}) {
            if items.contains(where:{$0.name=="error_code" && $0.value=="identity_already_exists"}) {
                throw ZiError("该登录方式已被其他账户使用。如需合并资料，请在管理登录方式中选择合并已有账户。")
            }
            throw ZiError("未取得授权。请核对登录方式或重试。")
        }
        let values=items.filter{$0.name=="code"}
        guard values.count==1,let code=values.first?.value,(1...512).contains(code.utf8.count) else {
            throw ZiError("授权结果不完整，请重试。")
        }
        let raw=try await transport.request("auth/v1/token?grant_type=pkce",["auth_code":code,"code_verifier":proof.verifier],nil)
        let login=try JSONDecoder().decode(Login.self,from:raw)
        guard !login.user.email.isEmpty,!login.access_token.isEmpty,!login.refresh_token.isEmpty,
              login.expires_at>Date().timeIntervalSince1970 else{throw ZiError("授权已失效。")}
        return login
    }
}
