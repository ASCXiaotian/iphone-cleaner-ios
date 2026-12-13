import Foundation

public enum CandidateInputError: Error {
    case invalidID
    case duplicateID
}

/// ID 是外部资源的精确标识，拒绝有歧义的值，不修改后再匹配。
func validateIDs(_ ids: [String]) throws {
    var seen = Set<String>()
    for id in ids {
        guard !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw CandidateInputError.invalidID
        }
        guard seen.insert(id).inserted else { throw CandidateInputError.duplicateID }
    }
}
