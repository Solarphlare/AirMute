import Foundation
import AppKit

private enum UserError: Error {
    case userHasNoAvatar
}

public struct AvatarDecorationData: Codable {
    public let asset: String
    public let skuId: String?
}

public class User: Codable {
    public let id: String
    public let username: String
    public let globalName: String?
    public let discriminator: String?
    public let avatar: String?
    public let avatarDecorationData: AvatarDecorationData?
    public let bot: Bool?
    public let system: Bool?
    public let mfaEnabled: Bool?
    public let locale: String?
    public let verified: Bool?
    public let email: String?
    public let flags: Int?
    public let premiumType: PremiumType?
    public let publicFlags: Int?

    private enum CodingKeys: String, CodingKey {
        case id
        case username
        case globalName  = "global_name"
        case discriminator
        case avatar
        case avatarDecorationData = "avatar_decoration_data"
        case bot
        case system
        case mfaEnabled  = "mfa_enabled"
        case locale
        case verified
        case email
        case flags
        case premiumType = "premium_type"
        case publicFlags = "public_flags"
    }

    /// Only the ID and the username are needed. If Discord changes any other field, it's left out instead of making
    /// the whole connection fail.
    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.username = try container.decode(String.self, forKey: .username)
        self.globalName = try? container.decode(String.self, forKey: .globalName)
        self.discriminator = try? container.decode(String.self, forKey: .discriminator)
        self.avatar = try? container.decode(String.self, forKey: .avatar)
        self.avatarDecorationData = try? container.decode(AvatarDecorationData.self, forKey: .avatarDecorationData)
        self.bot = try? container.decode(Bool.self, forKey: .bot)
        self.system = try? container.decode(Bool.self, forKey: .system)
        self.mfaEnabled = try? container.decode(Bool.self, forKey: .mfaEnabled)
        self.locale = try? container.decode(String.self, forKey: .locale)
        self.verified = try? container.decode(Bool.self, forKey: .verified)
        self.email = try? container.decode(String.self, forKey: .email)
        self.flags = try? container.decode(Int.self, forKey: .flags)
        self.premiumType = try? container.decode(PremiumType.self, forKey: .premiumType)
        self.publicFlags = try? container.decode(Int.self, forKey: .publicFlags)
    }

    public func fetchAvatarData(timeout: Int? = 10000) throws -> Data {
        guard let avatarHash = self.avatar else {
            throw UserError.userHasNoAvatar
        }
        
        return try fetchUserAvatarData(id: self.id, avatar: avatarHash, timeout: timeout)
    }

    public func fetchAvatarImage(timeout: Int? = 10000) throws -> NSImage {
        guard let avatarHash = self.avatar else {
            throw UserError.userHasNoAvatar
        }
        
        return try fetchUserAvatarImage(id: self.id, avatar: avatarHash, timeout: timeout)
    }
}
