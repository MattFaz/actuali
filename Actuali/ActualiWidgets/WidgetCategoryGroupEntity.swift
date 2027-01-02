import AppIntents

/// Category group choices offered in the widget's edit sheet. Backed by
/// the snapshot the app last wrote — the widget process has no database,
/// so it can only offer what the app has published.
struct WidgetCategoryGroupEntity: AppEntity, Identifiable {
    let id: String
    let name: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Category Group"

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    static let defaultQuery = WidgetCategoryGroupEntityQuery()
}

struct WidgetCategoryGroupEntityQuery: EntityQuery {
    private func allGroups() -> [WidgetCategoryGroupEntity] {
        guard let snapshot = WidgetSnapshotStore.standard()?.read() else { return [] }
        return snapshot.categoryGroups.map { WidgetCategoryGroupEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [WidgetCategoryGroupEntity.ID]) async throws -> [WidgetCategoryGroupEntity] {
        let byId = Dictionary(allGroups().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byId[$0] }
    }

    func suggestedEntities() async throws -> [WidgetCategoryGroupEntity] {
        allGroups()
    }
}
