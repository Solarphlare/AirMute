import Foundation

extension RPC {
    func authenticateOverRPC() throws -> ResponseAuthenticate {
        logger.info("[Auth] Trying to authenticate...")
        
        // The order goes from no interaction to asking the user. Only a clear rejection moves on to the next step.
        // Anything else (a timeout, no internet access) is thrown, so that a slow connection doesn't bring up the
        // authorization prompt.
        if let accessToken = loadAccessToken() {
            if let authentication = try authenticate(cached: accessToken) {
                return authentication
            }
            
            if let authentication = try authenticate(refreshing: accessToken) {
                return authentication
            }
        }
        
        logger.info("[Auth] No usable credentials, asking for authorization...")
        
        let authorization = try authorize(oAuth2Scopes: [.rpc, .rpcVoiceRead, .rpcVoiceWrite, .identify])
        let accessToken = try fetchAccessToken(code: authorization.data.code, redirectURI: "http://localhost")
        // Store it right away, so that the user isn't asked again if the next step fails.
        try store(accessToken, expires: nil)
        
        let authentication = try authenticate(accessToken: accessToken.accessToken)
        try store(accessToken, expires: authentication.data.expires)
        return authentication
    }
    
    /// Returns `nil` if the token has expired or was rejected.
    private func authenticate(cached accessToken: AccessToken) throws -> ResponseAuthenticate? {
        guard let expires = UserDefaults.standard.object(forKey: "token_expiry") as? Date, expires > Date() else {
            return nil
        }
        
        do {
            logger.info("[Auth] Loaded cached credentials")
            return try authenticate(accessToken: accessToken.accessToken)
        } catch CommandError.failed(let code, _) {
            logger.warning("[Auth] Discord rejected the cached credentials (\(code))")
            return nil
        }
    }
    
    /// Returns `nil` if there's no refresh token or it was rejected.
    private func authenticate(refreshing accessToken: AccessToken) throws -> ResponseAuthenticate? {
        guard let refreshToken = accessToken.refreshToken else { return nil }
        
        do {
            logger.info("[Auth] Refreshing credentials...")
            let refreshed = try refreshAccessToken(refreshToken)
            // Refreshing may invalidate the old token, so store the new one before doing anything that can fail.
            try store(refreshed, expires: nil)
            return try authenticate(accessToken: refreshed.accessToken)
        } catch HTTPError.failed(let code, _) where code == 400 {
            logger.warning("[Auth] The refresh token isn't valid anymore")
            return nil
        } catch CommandError.failed(let code, _) {
            logger.warning("[Auth] Discord rejected the refreshed credentials (\(code))")
            return nil
        }
    }
    
    private func loadAccessToken() -> AccessToken? {
        guard let data = UserDefaults.standard.data(forKey: "access_token") else { return nil }
        return try? AccessToken.from(data: data)
    }
    
    private func store(_ accessToken: AccessToken, expires: Date?) throws {
        let expires = expires ?? Date().addingTimeInterval(TimeInterval(accessToken.expiresIn))
        UserDefaults.standard.set(try NewJSONEncoder().encode(accessToken), forKey: "access_token")
        UserDefaults.standard.set(expires, forKey: "token_expiry")
    }
}
