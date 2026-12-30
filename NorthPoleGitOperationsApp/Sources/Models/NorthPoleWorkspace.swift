import Foundation

struct NorthPoleWorkspace: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var folderPaths: [String]
    var selectedFolderPath: String?

    init(
        id: UUID = UUID(),
        name: String,
        folderPaths: [String] = [],
        selectedFolderPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folderPaths = folderPaths
        self.selectedFolderPath = selectedFolderPath
    }
}
