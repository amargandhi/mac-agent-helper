// A word from a newer Mac costs just that entry in its reading. Settings still decode strictly.
private struct Known<T: Decodable>: Decodable {
    let value: T?
    init(from d: Decoder) throws {
        do { value = try T(from: d) }
        catch DecodingError.dataCorrupted(let c) {
            let path = c.codingPath.dropFirst(d.codingPath.count).map(\.stringValue)
            guard (T.self == DriveInfo.self || T.self == StorageRoot.self) && path == ["kind"]
                || T.self == AccountUsage.self && path == ["provider"]
                || T.self == AwakeStatus.self && path == ["mode"]
                || T.self == StoreStatus.self && (path == ["phase"] || path == ["spec", "tool"])
            else { throw DecodingError.dataCorrupted(c) }
            value = nil
        }
    }
}

extension KeyedDecodingContainer {
    func decode(_ t: [DriveInfo].Type, forKey k: Key) throws -> [DriveInfo] { try decode([Known<DriveInfo>].self, forKey: k).compactMap(\.value) }
    func decode(_ t: [AccountUsage].Type, forKey k: Key) throws -> [AccountUsage] { try decode([Known<AccountUsage>].self, forKey: k).compactMap(\.value) }
    func decodeIfPresent(_ t: AwakeStatus.Type, forKey k: Key) throws -> AwakeStatus? { try decodeIfPresent(Known<AwakeStatus>.self, forKey: k)?.value }
}

extension StorageStatus {
    private enum Fields: String, CodingKey { case roots, stores }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Fields.self)
        roots = try c.decode([Known<StorageRoot>].self, forKey: .roots).compactMap(\.value)
        stores = try c.decode([Known<StoreStatus>].self, forKey: .stores).compactMap(\.value)
    }
}
