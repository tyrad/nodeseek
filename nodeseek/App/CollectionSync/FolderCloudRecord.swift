import CloudKit

nonisolated enum FolderCloudRecord {
    static let zone = CKRecordZone(zoneName: "CollectionFolders")

    static func id(_ key: String) -> CKRecord.ID {
        CKRecord.ID(recordName: key, zoneID: zone.zoneID)
    }

    static func decode(_ record: CKRecord) throws -> FolderSyncRecord {
        guard let order = record["sortIndex"] as? NSNumber, order.doubleValue.isFinite,
              let timestamp = record["updatedAt"] as? NSNumber, timestamp.doubleValue.isFinite,
              let deleted = record["isDeleted"] as? NSNumber else { throw CocoaError(.coderReadCorrupt) }
        let subject: FolderSyncRecord.Subject
        switch record.recordType {
        case "CollectionFolder":
            guard record.recordID.recordName.hasPrefix("folder-"), let name = record["name"] as? String else {
                throw CocoaError(.coderReadCorrupt)
            }
            subject = .folder(id: String(record.recordID.recordName.dropFirst(7)), name: name)
        case "CollectionFolderEntry":
            guard let uid = record["uid"] as? NSNumber, let post = record["postID"] as? NSNumber,
                  let folder = record["folderID"] as? String else { throw CocoaError(.coderReadCorrupt) }
            subject = .entry(uid: uid.intValue, postID: post.intValue, folderID: folder)
        default: throw CocoaError(.coderInvalidValue)
        }
        let result = FolderSyncRecord(subject: subject, sortIndex: order.doubleValue,
                                      updatedAt: Date(timeIntervalSinceReferenceDate: timestamp.doubleValue),
                                      isDeleted: deleted.boolValue)
        guard id(result.key) == record.recordID else { throw CocoaError(.coderReadCorrupt) }
        return result
    }

    static func encode(_ value: FolderSyncRecord, fields: Data?) throws -> CKRecord {
        let record: CKRecord
        if let fields {
            let decoder = try NSKeyedUnarchiver(forReadingFrom: fields)
            defer { decoder.finishDecoding() }
            guard let restored = CKRecord(coder: decoder), restored.recordID == id(value.key) else {
                throw CocoaError(.coderReadCorrupt)
            }
            record = restored
        } else {
            let type: String
            switch value.subject {
            case .folder: type = "CollectionFolder"
            case .entry: type = "CollectionFolderEntry"
            }
            record = CKRecord(recordType: type, recordID: id(value.key))
        }
        switch value.subject {
        case .folder(_, let name):
            record["name"] = name
        case let .entry(uid, postID, folderID):
            record["uid"] = uid
            record["postID"] = postID
            record["folderID"] = folderID
        }
        record["sortIndex"] = value.sortIndex
        record["updatedAt"] = value.updatedAt.timeIntervalSinceReferenceDate
        record["isDeleted"] = NSNumber(value: value.isDeleted)
        return record
    }

    static func systemFields(_ record: CKRecord) -> Data {
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: encoder)
        encoder.finishEncoding()
        return encoder.encodedData
    }
}

nonisolated extension DeviceCollectionFolders {
    mutating func receiveCloudRecords(_ records: [CKRecord], deleted: [CKRecord.ID]) throws {
        let values = try records.map(FolderCloudRecord.decode)
        merge(values)
        for record in records { cloud?.systemFields[record.recordID.recordName] = FolderCloudRecord.systemFields(record) }
        detachDeletedFolders()
        acceptHardDeletions(Set(deleted.map(\.recordName)))
    }
}
