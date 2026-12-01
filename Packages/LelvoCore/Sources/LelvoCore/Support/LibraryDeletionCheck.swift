import Foundation

/// The "type the library's name" step of Settings › Delete library, as GitHub does before deleting a repository.
public enum LibraryDeletionCheck {
    /// True only when `typed` is the library's name exactly, apart from spaces at either end that a keyboard may add.
    /// Case counts and nothing is guessed: a near miss must never delete a library. An empty name never matches.
    public static func nameMatches(typed: String, title: String) -> Bool {
        let want = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !want.isEmpty else { return false }
        return typed.trimmingCharacters(in: .whitespacesAndNewlines) == want
    }
}
