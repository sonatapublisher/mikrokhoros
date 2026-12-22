// Copyright © 2026 mikrokhoros contributors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import MikroKhoros
import MikroKhorosTemplates

/// A bounded, additive explanation of whether a projection is complete.
///
/// Projection availability is deliberately a small public vocabulary.  The
/// underlying persistence error may contain paths, package metadata, or other
/// information that must not cross the Web trust boundary, so callers receive
/// only a stable code, a bounded scope, and (when it is already public) the
/// subject identity that could not be projected.
public struct WebProjectionIssue: Codable, Equatable, Sendable {
  public let code: String
  public let scope: String
  public let subjectID: String?

  public init(code: String, scope: String, subjectID: String? = nil) {
    self.code = String(code.prefix(64))
    self.scope = String(scope.prefix(64))
    self.subjectID = subjectID.map { String($0.prefix(128)) }
  }
}

/// Additive readiness metadata shared by every domain snapshot.
public struct WebProjectionAvailability: Codable, Equatable, Sendable {
  public let state: String
  public let issues: [WebProjectionIssue]

  private static let maximumIssues = 32

  public init(state: String = "ready", issues: [WebProjectionIssue] = []) {
    let boundedIssues = Array(issues.prefix(Self.maximumIssues))
    self.issues = boundedIssues
    self.state = boundedIssues.isEmpty && state != "degraded" ? "ready" : "degraded"
  }

  public init(issues: [WebProjectionIssue]) {
    self.init(state: issues.isEmpty ? "ready" : "degraded", issues: issues)
  }

  public static let ready = WebProjectionAvailability()
}

/// Typed failures that prevent a projection from producing even a degraded
/// snapshot. The values intentionally carry no persistence message: callers
/// may map ``publicCode`` to a safe response while keeping the underlying
/// error only in a host-side diagnostic.
public enum WebProjectionFailure: Error, Equatable, Sendable {
  case productBusy
  case notInitialized
  case invalidRequiredState
  case migrationRequired
  case missingRequiredResource
  case internalFailure

  public var publicCode: String {
    switch self {
    case .productBusy: "product_busy"
    // Expected uninitialized states are represented in successful snapshots.
    // If this reaches the transport as a fatal error, keep the public
    // vocabulary bounded rather than introducing a sixth browser code.
    case .notInitialized: "projection_unavailable"
    case .invalidRequiredState, .migrationRequired: "projection_unavailable"
    case .missingRequiredResource: "projection_unavailable"
    case .internalFailure: "projection_unavailable"
    }
  }
}

/// Bounded, domain-native read models for mikrokhoros Web. These snapshots
/// are deliberately independent of the human CLI renderer: a host reads the
/// canonical stores and receives only public product metadata.
public final class WebProjectionService: @unchecked Sendable {
  public let layout: ProductLayout

  private let maximumAgents: Int
  private let maximumSources: Int
  private let maximumPackages: Int
  private let maximumTemplates: Int
  private let maximumFields: Int
  private let maximumComponents: Int
  private let maximumEquipment: Int
  private let templateManifestLoader: @Sendable (String) throws -> ObjectPackageManifest

  /// Nested management metadata receives explicit, conservative ceilings. A
  /// package manifest is untrusted input, so an otherwise small inventory
  /// projection must not be made arbitrarily large by one declared interface.
  private static let maximumManagementParameters = 32
  private static let maximumManagementChoices = 64
  private static let maximumManagementCapabilities = 32
  private static let maximumManagementResults = 32
  /// Result schemas are declarative package metadata. Keep their recursive
  /// shape finite at the Web boundary even if a package was assembled in
  /// memory rather than decoded from the bounded package file.
  private static let maximumManagementSchemaDepth = 8
  /// An agent runtime itself constrains this queue, but projections retain an
  /// independent cap so a malformed persisted document cannot turn an agent
  /// list request into an unbounded response.
  private static let maximumUnreadNotifications = 64
  private static let maximumMetadataCharacters = 512
  private static let maximumDefaultCharacters = 512
  /// Current values are user data rather than package metadata. Keep them
  /// bounded for the browser contract while allowing the full 4,096-character
  /// path/profile limit (and ordinary long text) to survive a reopen.
  private static let maximumCurrentCharacters = 256 * 1_024
  private static let maximumReportTitleCharacters = 8_192
  private static let maximumReportBodyCharacters = 1_048_576
  private static let maximumReportPayloadBytes = 1_048_576

  public convenience init(
    layout: ProductLayout,
    maximumAgents: Int = 256,
    maximumSources: Int = 512,
    maximumPackages: Int = 256,
    maximumTemplates: Int = 64,
    maximumFields: Int = 64,
    maximumComponents: Int = 128,
    maximumEquipment: Int = 4
  ) {
    self.init(
      layout: layout,
      maximumAgents: maximumAgents,
      maximumSources: maximumSources,
      maximumPackages: maximumPackages,
      maximumTemplates: maximumTemplates,
      maximumFields: maximumFields,
      maximumComponents: maximumComponents,
      maximumEquipment: maximumEquipment,
      templateManifestLoader: FirstPartyPackageCatalog.manifest(named:)
    )
  }

  /// Internal dependency injection keeps the projection's catalog lookup
  /// deterministic in focused tests without exposing a second runtime
  /// dependency to callers. Production construction always uses the
  /// first-party catalog above.
  init(
    layout: ProductLayout,
    maximumAgents: Int = 256,
    maximumSources: Int = 512,
    maximumPackages: Int = 256,
    maximumTemplates: Int = 64,
    maximumFields: Int = 64,
    maximumComponents: Int = 128,
    maximumEquipment: Int = 4,
    templateManifestLoader: @escaping @Sendable (String) throws -> ObjectPackageManifest
  ) {
    self.layout = layout
    self.maximumAgents = Self.clamped(maximumAgents, upper: 512)
    self.maximumSources = Self.clamped(maximumSources, upper: 1_024)
    self.maximumPackages = Self.clamped(maximumPackages, upper: 512)
    self.maximumTemplates = Self.clamped(maximumTemplates, upper: 128)
    self.maximumFields = Self.clamped(maximumFields, upper: 128)
    self.maximumComponents = Self.clamped(maximumComponents, upper: 256)
    self.maximumEquipment = Self.clamped(maximumEquipment, upper: 4)
    self.templateManifestLoader = templateManifestLoader
  }

  public func agents(request: WebCatalogRequest = .init()) throws -> NativeAgentManagerSnapshot {
    try withReadContext { context in
      try agents(readContext: context, request: request)
    }
  }

  /// Projects agents within an existing read transaction.
  public func agents(readContext context: ProductReadContext, request: WebCatalogRequest = .init())
    throws
    -> NativeAgentManagerSnapshot
  {
    guard context.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    let agentStore = try context.agentStore()
    let allAgents = agentStore.allAgents()
    let matches = allAgents.filter { request.matches([$0.name, $0.id]) }
    let page = request.window(
      total: matches.count, maximum: maximumAgents,
      selectedIndex: request.focus.flatMap { id in matches.firstIndex { $0.id == id } }
    )
    let sourceAgents = Array(page.slice(matches))
    var issues: [WebProjectionIssue] = []

    // The catalog is useful for labels, but an unavailable catalog should
    // not hide otherwise valid agent identities. Presence loading below can
    // still use the exact world assignment and world document directly.
    var worldNames: [String: String] = [:]
    do {
      worldNames = Dictionary(
        uniqueKeysWithValues: try context.catalog().allWorlds().map { ($0.id, $0.name) })
    } catch {
      issues.append(
        WebProjectionIssue(code: "world_catalog_unavailable", scope: "agent_assignments")
      )
    }

    var presences: [String: NativeAgentPresence] = [:]
    let assignedAgents = sourceAgents.filter { $0.worldAssignment != nil }
    if !assignedAgents.isEmpty {
      do {
        let result = try activePresences(
          for: sourceAgents,
          worldNames: worldNames,
          context: context
        )
        presences = result.presences
        issues.append(contentsOf: result.issues)
      } catch {
        // Inventory is needed only to materialize active world presence. A
        // damaged inventory must not prevent the Agent Manager from showing
        // identities and assignments.
        issues.append(
          WebProjectionIssue(code: "agent_presence_unavailable", scope: "agent_presence")
        )
      }
    }

    let rows = try sourceAgents.map { source in
      let presence = presences[source.id]
      return NativeAgentRow(
        id: source.id,
        name: source.name,
        maximumActionsPerResponse: source.maximumActionsPerResponse,
        hasProfile: source.profile != nil,
        profileValues: nil,
        worldAssignment: source.worldAssignment.map {
          NativeAgentAssignment(
            worldID: $0.worldID,
            assignedAt: $0.assignedAt,
            worldName: worldNames[$0.worldID]
          )
        },
        activePresence: presence,
        notifications: presence?.notifications ?? .none,
        visual: try StableVisualIdentity.snapshot(for: source.id),
        createdAt: source.createdAt,
        updatedAt: source.updatedAt
      )
    }
    return NativeAgentManagerSnapshot(
      agents: rows,
      count: allAgents.count,
      page: page,
      availability: WebProjectionAvailability(issues: issues)
    )
  }

  public func inventory(request: WebCatalogRequest = .init()) throws -> NativeInventorySnapshot {
    try withReadContext { context in
      try inventory(readContext: context, request: request)
    }
  }

  /// Projects Inventory within an existing read transaction.
  public func inventory(
    readContext context: ProductReadContext, request: WebCatalogRequest = .init()
  ) throws
    -> NativeInventorySnapshot
  {
    guard context.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    let inventory = try context.inventoryStore()
    // Template-owned compatibility sources are retained for exact legacy
    // lineage and repair, but package/template internals are not part of the
    // human Inventory IA.  Project only reusable General sources and explicit
    // World sources so an upgraded default-khoros product does not show both
    // the current built-in source and its retained template source.
    let allSources = inventory.humanInventoryObjects()
    let matches = allSources.filter { request.matches([$0.name, $0.id]) }
    let page = request.window(
      total: matches.count, maximum: maximumSources,
      selectedIndex: request.focus.flatMap { id in matches.firstIndex { $0.id == id } }
    )
    let sources = Array(page.slice(matches))
    var issues: [WebProjectionIssue] = []
    let worldRows = inventoryWorldRows(
      sources: allSources,
      visibleWorlds: Set(sources.compactMap { $0.scope.worldID }),
      context: context,
      issues: &issues
    )
    let sourceCounts = Dictionary(grouping: allSources, by: \.folderID)
      .mapValues(\.count)
    let folders = inventory.allInventoryFolders().prefix(maximumSources).map {
      NativeInventoryFolderRow(
        id: $0.id,
        name: $0.name,
        parentID: $0.parentID,
        sourceCount: sourceCounts[$0.id, default: 0]
      )
    }
    var readinessByID: [String: InventoryReadiness] = [:]
    for source in allSources {
      do {
        readinessByID[source.id] = try inventory.readiness(of: source)
      } catch {
        issues.append(
          WebProjectionIssue(
            code: "inventory_readiness_unavailable",
            scope: "inventory_source",
            subjectID: source.id
          )
        )
      }
    }
    var readySourceCount = readinessByID.values.lazy.filter(\.ready).count
    let rows = sources.map { source -> NativeInventorySourceRow in
      let readiness =
        readinessByID[source.id]
        ?? InventoryReadiness(
          missingConfiguration: ["unavailable"],
          missingCredentials: [],
          missingCapabilities: []
        )
      let package = try? inventory.package(contentHash: source.packageHash).manifest
      if readinessByID[source.id] == nil || package == nil {
        issues.append(
          WebProjectionIssue(
            code: "inventory_source_unavailable",
            scope: "inventory_source",
            subjectID: source.id
          )
        )
      }
      if readiness.ready, package == nil { readySourceCount = max(0, readySourceCount - 1) }
      let effectiveConfiguration = inventory.effectiveConfiguration(of: source)
      let effectiveCredentialHandles = inventory.effectiveCredentialHandles(of: source)
      let credentialSources =
        package.map {
          credentialSourceMap(
            for: source,
            fields: $0.management.fields,
            effectiveHandles: effectiveCredentialHandles
          )
        } ?? [:]
      let management =
        package.map {
          managementContract(
            for: $0.management,
            configuration: effectiveConfiguration,
            credentialHandles: effectiveCredentialHandles,
            credentialSources: credentialSources,
            localConfiguration: source.isFork
              ? source.configurationOverrides
              : source.configuration,
            inheritsFromGeneral: source.isFork
          )
        }
        ?? NativeManagementContract(fields: [], actions: [], views: [], notifications: [])
      let parts = request.parts(
        total: package.map { $0.ownedObjects.count + 1 } ?? 0,
        maximum: maximumComponents, selected: request.focus == source.id
      )
      let composition =
        package.map { manifest -> [NativeInventoryCompositionNode] in
          let root = NativeInventoryCompositionNode(
            nodeKey: "root",
            title: manifest.object.name,
            summary: manifest.object.summary,
            parentNodeKey: nil,
            kind: "source"
          )
          let includeRoot = parts.offset == 0
          let children = manifest.ownedObjects
            .dropFirst(max(0, parts.offset - 1))
            .prefix(parts.limit - (includeRoot ? 1 : 0)).map {
              NativeInventoryCompositionNode(
                nodeKey: $0.id,
                title: $0.object.name,
                summary: $0.object.summary,
                // Keep the graph edge explicit. A child owned directly by the
                // source root still has `root` as its parent; collapsing that
                // edge into nil makes it look like a second root in the human
                // composition view.
                parentNodeKey: $0.parent,
                kind: "owned"
              )
            }
          return (includeRoot ? [root] : []) + children
        } ?? []
      return NativeInventorySourceRow(
        id: source.id,
        name: source.name,
        folderID: source.folderID,
        packageID: source.packageID,
        packageVersion: source.packageVersion,
        packageHash: source.packageHash,
        revision: source.revision,
        configurationFieldIDs: effectiveConfiguration.keys.sorted().prefix(maximumFields).map {
          $0
        },
        // This is an effective-presence list, never a handle list. A secret
        // inherited from General therefore remains visible as configured to
        // the human form while its opaque credential ID stays host-side.
        credentialFieldIDs: effectiveCredentialHandles.keys.sorted().prefix(maximumFields).map {
          $0
        },
        requestedCapabilityIDs: source.requestedCapabilities.map(\.rawValue).sorted(),
        grantedCapabilityIDs: source.grantedCapabilities.map(\.rawValue).sorted(),
        readiness: NativeInventoryReadiness(
          isReady: readiness.ready && package != nil,
          missingConfigurationFieldIDs: Array(
            readiness.missingConfiguration.prefix(maximumFields)),
          missingCredentialFieldIDs: Array(readiness.missingCredentials.prefix(maximumFields)),
          missingCapabilityIDs: readiness.missingCapabilities.map(\.rawValue).sorted()
        ),
        management: management,
        composition: composition,
        partPage: parts,
        worldBindingID: source.worldBinding?.worldID,
        forkProvenance: source.forkProvenance.map {
          NativeInventoryForkProvenance(
            parentSourceID: $0.parentInventoryObjectID,
            parentRevision: $0.parentRevision,
            forkedAt: $0.forkedAt
          )
        },
        templateSource: source.templateSource.map {
          NativeTemplateSourceReference(
            templateID: $0.templateID,
            templateVersion: $0.templateVersion,
            componentKey: $0.componentKey
          )
        },
        visual: (try? StableVisualIdentity.snapshot(for: source.id))
          ?? WorldVisualIdentitySnapshot(shapeIndex: 0, colorIndex: 0),
        updatedAt: source.updatedAt,
        scope: source.scope.isGeneral ? "general" : "world",
        origin: inventoryOrigin(for: source),
        worldID: source.scope.worldID,
        parentSourceID: source.origin.parentInventoryObjectID,
        inheritsFromGeneral: source.inheritsConfigurationFromGeneral
      )
    }
    return NativeInventorySnapshot(
      folders: Array(folders),
      sources: rows,
      worlds: worldRows,
      counts: NativeInventoryCounts(
        folders: inventory.allInventoryFolders().count,
        sources: allSources.count,
        readySources: readySourceCount
      ),
      page: page,
      availability: WebProjectionAvailability(issues: issues)
    )
  }

  /// Builds the explicit Inventory navigation groups from the world catalog
  /// and the durable world binding on each source.  The catalog remains the
  /// authority for which Worlds exist; source bindings are only used for
  /// counts and to surface a bounded degraded row when a stale binding is
  /// encountered.
  private func inventoryWorldRows(
    sources: [InventoryObjectRecord],
    visibleWorlds: Set<String>,
    context: ProductReadContext,
    issues: inout [WebProjectionIssue]
  ) -> [NativeInventoryWorldRow] {
    var sourceCounts: [String: Int] = [:]
    for source in sources {
      guard let worldID = source.scope.worldID, InventoryIdentity.isValid(worldID) else {
        continue
      }
      sourceCounts[worldID, default: 0] += 1
    }

    var rows: [NativeInventoryWorldRow] = []
    var knownWorldIDs = Set<String>()
    do {
      let catalog = try context.catalog().allWorlds()
      // A later page must include its actual World labels, even when there
      // are more Worlds than this projection can display at once.
      let visible = catalog.filter { visibleWorlds.contains($0.id) }
      let other = catalog.lazy.filter { !visibleWorlds.contains($0.id) }
      for world in visible + other.prefix(max(0, maximumSources - visibleWorlds.count)) {
        knownWorldIDs.insert(world.id)
        rows.append(
          NativeInventoryWorldRow(
            id: world.id,
            name: world.name,
            sourceCount: sourceCounts[world.id, default: 0]
          )
        )
      }
    } catch {
      issues.append(
        WebProjectionIssue(code: "world_catalog_unavailable", scope: "inventory_worlds")
      )
    }

    // A source can outlive a removed/unreadable catalog entry. Keep that
    // exact identity visible rather than silently dropping an installed
    // source; the degraded issue makes the missing world explicit.
    let staleWorldIDs = sourceCounts.keys
      .filter { visibleWorlds.contains($0) && !knownWorldIDs.contains($0) }
      .sorted()
    for worldID in staleWorldIDs.prefix(max(0, maximumSources - rows.count)) {
      rows.append(
        NativeInventoryWorldRow(
          id: worldID,
          name: worldID,
          sourceCount: sourceCounts[worldID, default: 0]
        )
      )
      issues.append(
        WebProjectionIssue(
          code: "inventory_world_unavailable",
          scope: "inventory_world",
          subjectID: worldID
        )
      )
    }
    return rows
  }

  private func inventoryOrigin(for source: InventoryObjectRecord) -> String {
    switch source.origin {
    case .general:
      return "general"
    case .worldDirect:
      return "world_direct"
    case .forkedFromGeneral:
      return "forked_from_general"
    }
  }

  public func packages() throws -> NativePackagesSnapshot {
    try withReadContext { context in
      try packages(readContext: context)
    }
  }

  /// Projects the package catalog within an existing read transaction.
  public func packages(readContext context: ProductReadContext) throws
    -> NativePackagesSnapshot
  {
    guard context.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    let inventory = try context.inventoryStore()
    let retained = Array(
      inventory.document.packages.sorted {
        if $0.manifest.id != $1.manifest.id { return $0.manifest.id < $1.manifest.id }
        if $0.manifest.version != $1.manifest.version {
          return $0.manifest.version < $1.manifest.version
        }
        return $0.contentHash < $1.contentHash
      }.prefix(maximumPackages))
    let allSources = inventory.allInventoryObjects(includeDeleted: true)
    let activeSources = inventory.allInventoryObjects()
    let retainedRows = retained.map { package in
      NativeRetainedPackageRow(
        id: package.manifest.id,
        version: package.manifest.version,
        contentHash: package.contentHash,
        displayName: boundedMetadata(package.manifest.displayName),
        summary: boundedMetadata(package.manifest.object.summary),
        runtime: package.manifest.runtime.rawValue,
        visible: package.visible,
        installedAt: package.installedAt,
        sourceCount: activeSources.filter { $0.packageHash == package.contentHash }.count,
        retainedSourceCount: allSources.filter { $0.packageHash == package.contentHash }.count,
        management: managementSummary(for: package.manifest.management)
      )
    }
    let installedVisible = Set(
      inventory.document.packages.filter(\.visible).map {
        "\($0.manifest.id)\u{0}\($0.manifest.version)"
      }
    )
    let availableManifests = uniqueAvailableManifests(
      FirstPartyPackageCatalog.available
        + inventory.document.packages.filter(\.visible).map(\.manifest)
    )
    let availableRows = availableManifests.prefix(maximumPackages).map { manifest in
      NativeAvailablePackageRow(
        id: manifest.id,
        version: manifest.version,
        displayName: boundedMetadata(manifest.displayName),
        summary: boundedMetadata(manifest.object.summary),
        runtime: manifest.runtime.rawValue,
        requestedCapabilityIDs: Array(
          manifest.requestedCapabilities.map(\.rawValue).sorted().prefix(
            Self.maximumManagementCapabilities
          )
        ),
        isInstalled: installedVisible.contains("\(manifest.id)\u{0}\(manifest.version)"),
        management: managementSummary(for: manifest.management)
      )
    }
    return NativePackagesSnapshot(
      packages: Array(availableRows),
      retainedPackages: retainedRows,
      counts: NativePackageCounts(
        available: availableManifests.count,
        retained: inventory.document.packages.count
      ),
      availability: .ready
    )
  }

  public func templates(request: WebCatalogRequest = .init()) throws -> NativeTemplatesSnapshot {
    try withReadContext { context in
      try templates(readContext: context, request: request)
    }
  }

  /// Projects the template catalog within an existing read transaction.
  public func templates(
    readContext context: ProductReadContext, request: WebCatalogRequest = .init()
  ) throws
    -> NativeTemplatesSnapshot
  {
    guard context.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    var issues: [WebProjectionIssue] = []
    let installed = WorldTemplateCatalog.installedCLI().definitions
    let userStore: UserWorldTemplateStore?
    do {
      userStore = try context.templateStore()
    } catch {
      issues.append(WebProjectionIssue(code: "user_template_store_unavailable", scope: "templates"))
      userStore = nil
    }
    let choices = userStore?.choices() ?? []
    let definitions = installed.filter { request.matches([$0.displayName, $0.id, $0.version]) }
    let userChoices = choices.filter {
      request.matches([$0.displayName, $0.id.rawValue, $0.version.description])
    }
    // One ordered index covers both origins. Resolve only this page's user
    // definitions and never let an unavailable row shift another page's offset.
    let keys =
      definitions.map { ($0.id, $0.version, $0.contentHash) }
      + userChoices.map { ($0.id.rawValue, $0.version.description, $0.contentHash.rawValue) }
    let selected = request.focus.flatMap { focus in
      keys.firstIndex { key in
        focus == key.0 || focus == "\(key.0)@\(key.1)" || focus == "\(key.0)@\(key.1)#\(key.2)"
      }
    }
    let page = request.window(total: keys.count, maximum: maximumTemplates, selectedIndex: selected)
    let builtIns = page.slice(Array(definitions))
    var allRows: [NativeTemplateRow] = builtIns.indices.map { index in
      let definition = builtIns[index]
      let placementResult = templatePlacements(for: definition)
      issues.append(contentsOf: placementResult.issues)
      let parts = request.parts(
        total: placementResult.placements.count, maximum: maximumComponents,
        selected: selected == index
      )
      let placements = parts.slice(placementResult.placements)
      let visible = Set(placements.map(\.componentKey))
      let components = definition.components.filter { visible.contains($0.key) }.map {
        NativeTemplateComponentRow(
          key: $0.key,
          packageID: $0.packageID,
          packageVersion: $0.packageVersion,
          inventoryName: $0.inventoryName,
          requestedCoordinate: WorldCoordinateSnapshot($0.coordinate),
          ownedObjectKeys: Array($0.ownedObjectKeys.prefix(maximumComponents))
        )
      }
      return NativeTemplateRow(
        id: definition.id,
        version: definition.version,
        displayName: boundedMetadata(definition.displayName),
        summary: boundedMetadata(definition.summary),
        contentHash: definition.contentHash,
        trusted: true,
        origin: "built-in",
        isBuiltIn: true,
        components: components,
        placements: Array(placements),
        partPage: parts,
        componentCount: definition.components.count
      )
    }
    if let userStore {
      let visibleChoices = userChoices.dropFirst(max(0, page.offset - definitions.count))
        .prefix(page.limit - builtIns.count)
      for index in visibleChoices.indices {
        let choice = visibleChoices[index]
        guard
          let definition = try? userStore.resolve(
            id: choice.id,
            version: choice.version,
            contentHash: choice.contentHash
          )
        else {
          issues.append(
            WebProjectionIssue(
              code: "user_template_unavailable",
              scope: "template",
              subjectID: choice.id.rawValue
            )
          )
          continue
        }
        let nodes = definition.nodes
        let parts = request.parts(
          total: nodes.count, maximum: maximumComponents,
          selected: selected == definitions.count + index
        )
        let visibleNodes = parts.slice(nodes)
        let visible = Set(visibleNodes.map(\.sourceID))
        let rootsBySource = Dictionary(
          grouping: nodes.filter { $0.parentID == nil }, by: \.sourceID)
        let components = definition.sources.filter { visible.contains($0.id) }.map { source in
          let root = rootsBySource[source.id]?.sorted {
            if $0.coordinate != $1.coordinate { return $0.coordinate < $1.coordinate }
            return $0.id.rawValue < $1.id.rawValue
          }.first
          let nodeIDs = visibleNodes.filter { $0.sourceID == source.id && $0.parentID != nil }
            .map { $0.id.rawValue }
            .sorted()
          return NativeTemplateComponentRow(
            key: source.id.rawValue,
            packageID: source.definition.id.rawValue,
            packageVersion: source.definition.version.description,
            inventoryName: boundedMetadata(source.displayName ?? source.definition.id.rawValue),
            requestedCoordinate: WorldCoordinateSnapshot(
              x: root?.coordinate.x ?? 0,
              y: root?.coordinate.y ?? 0
            ),
            ownedObjectKeys: Array(nodeIDs.prefix(maximumComponents))
          )
        }
        let placements = visibleNodes.map { node in
          NativeTemplatePlacementRow(
            componentKey: node.sourceID.rawValue,
            kind: node.parentID == nil ? "source" : "owned",
            id: node.id.rawValue,
            displayName: boundedMetadata(node.title),
            parentID: node.parentID?.rawValue,
            requestedCoordinate: WorldCoordinateSnapshot(
              x: node.coordinate.x,
              y: node.coordinate.y
            )
          )
        }
        allRows.append(
          NativeTemplateRow(
            id: definition.id.rawValue,
            version: definition.version.description,
            displayName: boundedMetadata(definition.displayName),
            summary: boundedMetadata(definition.summary),
            contentHash: definition.contentHash.rawValue,
            trusted: false,
            origin: "user",
            isBuiltIn: false,
            components: Array(components),
            placements: Array(placements),
            partPage: parts,
            componentCount: definition.sources.count
          )
        )
      }
    }
    return NativeTemplatesSnapshot(
      templates: allRows,
      count: installed.count + choices.count,
      page: page,
      availability: WebProjectionAvailability(issues: issues)
    )
  }

  public func settings() throws -> NativeSettingsSnapshot {
    try withReadContext { context in
      try settings(readContext: context)
    }
  }

  public func settingsDiagnosed() async throws -> NativeSettingsSnapshot {
    let snapshot = try withReadContext { context in
      try settings(readContext: context)
    }
    let registry = AIAdapterRegistry.loadDefault()
    let diagnosed = await registry.diagnose()
      .sorted { $0.definition.id < $1.definition.id }
      .prefix(maximumPackages)
      .map { availability in
        let reasoning = Set(
          availability.models.flatMap(\.reasoningOptions)
            + (registry.localDefinition(id: availability.definition.id)?.reasoningOptions ?? [])
        ).sorted()
        let serviceTiers = Set(
          availability.models.flatMap(\.serviceTierOptions)
            + (registry.localDefinition(id: availability.definition.id)?.serviceTierOptions ?? [])
        ).sorted()
        return NativeAdapterRow(
          id: availability.definition.id,
          label: availability.definition.name,
          declared: true,
          detected: availability.isDetected,
          status: availability.status.rawValue,
          executable: availability.resolvedExecutable.map {
            URL(fileURLWithPath: $0).lastPathComponent
          },
          version: availability.version,
          auth: availability.authStatus.rawValue,
          modelSource: availability.modelSource.rawValue,
          models: availability.models.map(\.id),
          reasoning: reasoning,
          serviceTiers: serviceTiers
        )
      }
    return NativeSettingsSnapshot(
      groups: snapshot.groups,
      currentWorld: snapshot.currentWorld,
      status: snapshot.status,
      counts: snapshot.counts,
      adapters: Array(diagnosed),
      availability: snapshot.availability
    )
  }

  /// Projects settings and its subsystem readiness within an existing read
  /// transaction.
  public func settings(readContext context: ProductReadContext) throws
    -> NativeSettingsSnapshot
  {
    guard context.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    let configuration = try context.configuration()
    let settingRows = Dictionary(grouping: ConfigurationKey.all, by: settingsGroupID)
    let order = ["agents", "runtime", "console", "presentation"]
    let groups = order.compactMap { id -> NativeSettingsGroup? in
      guard let keys = settingRows[id] else { return nil }
      return NativeSettingsGroup(
        id: id,
        label: settingsGroupLabel(id),
        settings: keys.sorted { $0.path < $1.path }.prefix(maximumFields).map {
          NativeSettingRow(
            key: $0.path, label: $0.path, value: $0.value(in: configuration).description)
        }
      )
    }
    let registry = AIAdapterRegistry.loadDefault()
    let environment = ProcessInfo.processInfo.environment
    let adapters = registry.definitions.map { definition -> AIAdapterAvailability in
      guard definition.category == .localCLI,
        let local = registry.localDefinition(id: definition.id)
      else {
        return AIAdapterAvailability(definition: definition, status: .ready)
      }
      let executable = AIExecutableResolver.resolve(
        definition: local, environment: environment
      )
      return AIAdapterAvailability(
        definition: definition,
        status: executable == nil ? .notInstalled : .installed,
        resolvedExecutable: executable,
        authStatus: .unknown,
        modelSource: .fallback,
        models: local.fallbackModels
      )
    }.sorted { $0.definition.id < $1.definition.id }
      .prefix(
        maximumPackages
      ).map {
        NativeAdapterRow(
          id: $0.definition.id,
          label: $0.definition.name,
          declared: true,
          detected: $0.isDetected,
          status: $0.status.rawValue,
          executable: $0.resolvedExecutable.map { URL(fileURLWithPath: $0).lastPathComponent },
          version: $0.version,
          auth: $0.authStatus.rawValue,
          modelSource: $0.modelSource.rawValue,
          models: $0.models.map(\.id),
          reasoning: [],
          serviceTiers: []
        )
      }

    var issues: [WebProjectionIssue] = []
    var catalog: WorldCatalogStore?
    do {
      catalog = try context.catalog()
    } catch {
      issues.append(WebProjectionIssue(code: "world_catalog_unavailable", scope: "settings"))
    }

    var agentStore: AgentStore?
    do {
      agentStore = try context.agentStore()
    } catch {
      issues.append(WebProjectionIssue(code: "agent_store_unavailable", scope: "settings"))
    }

    var inventory: InventoryStore?
    do {
      inventory = try context.inventoryStore()
    } catch {
      issues.append(WebProjectionIssue(code: "inventory_store_unavailable", scope: "settings"))
    }

    let templateCount = WorldTemplateCatalog.installedCLI().definitions.count
    return NativeSettingsSnapshot(
      groups: groups,
      currentWorld: catalog?.currentWorld.map {
        NativeCurrentWorld(id: $0.id, name: $0.name)
      },
      status: NativeSettingsStatus(
        state: issues.isEmpty ? "ready" : "degraded",
        hasCurrentWorld: catalog?.currentWorld != nil
      ),
      counts: NativeProductCounts(
        worlds: catalog?.allWorlds().count ?? 0,
        agents: agentStore?.allAgents().count ?? 0,
        inventorySources: inventory?.humanInventoryObjects().count ?? 0,
        packages: inventory?.document.packages.count ?? 0,
        templates: templateCount
      ),
      adapters: adapters,
      availability: WebProjectionAvailability(issues: issues)
    )
  }

  private struct PresenceProjectionResult {
    let presences: [String: NativeAgentPresence]
    let issues: [WebProjectionIssue]
  }

  private func activePresences(
    for sources: [UserAgentRecord],
    worldNames: [String: String],
    context: ProductReadContext
  ) throws -> PresenceProjectionResult {
    let sourceWorlds = Set(sources.compactMap(\.worldAssignment?.worldID))
    let boundedWorlds = Array(sourceWorlds.sorted().prefix(maximumAgents))
    var result: [String: NativeAgentPresence] = [:]
    var issues: [WebProjectionIssue] = []
    for worldID in boundedWorlds {
      do {
        let worldDocument = try context.worldDocument(worldID: worldID)
        guard worldDocument.worldID == worldID, worldDocument.credit != nil else {
          issues.append(
            WebProjectionIssue(
              code: "world_presence_unavailable",
              scope: "agent_presence",
              subjectID: worldID
            )
          )
          continue
        }
        let runtime = try context.worldRuntime(worldID: worldID)
        var runtimeAgentIDs: Set<String> = []
        for agent in runtime.harness.agents {
          runtimeAgentIDs.insert(agent.hash)
          guard result[agent.hash] == nil else { continue }
          guard let source = sources.first(where: { $0.id == agent.hash }) else { continue }
          guard source.worldAssignment?.worldID == worldID else { continue }
          do {
            let equipment = try agent.holdings.occupiedRoots.prefix(maximumEquipment).map {
              NativeAgentEquipment(
                id: $0.hash,
                name: $0.name,
                visual: try StableVisualIdentity.snapshot(for: $0.hash)
              )
            }
            result[agent.hash] = NativeAgentPresence(
              isActive: agent.isInWorld,
              worldID: worldID,
              worldName: worldNames[worldID],
              containerID: agent.space.owner.hash,
              coordinate: WorldCoordinateSnapshot(agent.coordinate),
              equipment: equipment,
              equipmentCount: agent.holdings.occupiedRoots.count,
              lifecycle: try lifecycleObjects(for: source, runtime: runtime),
              holdings: try holdingSlots(for: agent),
              primaryHoldingID: agent.primaryHeldObject?.hash,
              notifications: notificationSummary(for: agent)
            )
          } catch {
            issues.append(
              WebProjectionIssue(
                code: "agent_presence_unavailable",
                scope: "agent_presence",
                subjectID: source.id
              )
            )
          }
        }
        // An assignment is user-visible even when the corresponding world
        // runtime does not contain the agent. Keep the identity row and make
        // the missing presence explicit rather than silently presenting an
        // apparently healthy, but incomplete, projection.
        for source in sources
        where source.worldAssignment?.worldID == worldID
          && !runtimeAgentIDs.contains(source.id)
        {
          issues.append(
            WebProjectionIssue(
              code: "agent_presence_unavailable",
              scope: "agent_presence",
              subjectID: source.id
            )
          )
        }
      } catch {
        issues.append(
          WebProjectionIssue(
            code: "world_presence_unavailable",
            scope: "agent_presence",
            subjectID: worldID
          )
        )
      }
    }
    return PresenceProjectionResult(presences: result, issues: issues)
  }

  /// Produces the bounded, host-safe representation of a declared management
  /// interface. World-object projections share this exact contract so an
  /// browser surface never serializes declarative action implementations,
  /// raw source configuration, credentials, or unbounded package metadata.
  func managementContract(
    for management: ObjectManagementInterface,
    configuration: [String: JSONValue] = [:],
    credentialHandles: [String: String] = [:],
    credentialSources: [String: String] = [:],
    localConfiguration: [String: JSONValue]? = nil,
    inheritsFromGeneral: Bool = false
  ) -> NativeManagementContract {
    NativeManagementContract(
      fields: management.fields.prefix(maximumFields).map {
        let current = resolvedManagementValue(
          for: $0,
          configuration: configuration,
          credentialHandles: credentialHandles,
          credentialSource: credentialSources[$0.id],
          localConfiguration: localConfiguration,
          inheritsFromGeneral: inheritsFromGeneral
        )
        return NativeManagementField(
          id: $0.id,
          label: boundedMetadata($0.label),
          summary: boundedMetadata($0.summary),
          kind: $0.kind.rawValue,
          control: $0.control.rawValue,
          required: $0.required,
          deployable: $0.deployable,
          defaultValue: safeDefault(
            $0.defaultValue,
            kind: $0.kind,
            control: $0.control,
            maximumCharacters: Self.maximumDefaultCharacters
          ),
          currentValue: current.current,
          effectiveValue: current.effective,
          valueSource: current.source,
          credentialSource: current.credentialSource,
          valueShape: $0.valueShape.rawValue,
          optionSource: $0.optionSource.rawValue,
          completion: boundedCompletion($0.completion),
          choices: boundedChoices($0.choices),
          minimum: $0.minimum,
          maximum: $0.maximum,
          minimumCharacters: $0.minimumCharacters,
          maximumCharacters: $0.maximumCharacters
        )
      },
      actions: management.actions.prefix(maximumFields).map {
        let parameters = Array($0.parameters.prefix(Self.maximumManagementParameters))
        let fieldsByID = Dictionary(uniqueKeysWithValues: $0.inputFields.map { ($0.id, $0) })
        let inputFields = parameters.compactMap { parameter -> NativeManagementField? in
          guard let field = fieldsByID[parameter] else { return nil }
          let defaultValue = safeDefault(
            field.defaultValue,
            kind: field.kind,
            control: field.control,
            maximumCharacters: Self.maximumDefaultCharacters
          )
          return NativeManagementField(
            id: field.id,
            label: boundedMetadata(field.label),
            summary: boundedMetadata(field.summary),
            kind: field.kind.rawValue,
            control: field.control.rawValue,
            required: field.required,
            deployable: field.deployable,
            defaultValue: defaultValue,
            currentValue: nil,
            effectiveValue: defaultValue,
            valueSource: defaultValue == nil ? "absent" : "default",
            credentialSource: nil,
            valueShape: field.valueShape.rawValue,
            optionSource: field.optionSource.rawValue,
            completion: boundedCompletion(field.completion),
            choices: boundedChoices(field.choices),
            minimum: field.minimum,
            maximum: field.maximum,
            minimumCharacters: field.minimumCharacters,
            maximumCharacters: field.maximumCharacters
          )
        }
        return NativeManagementAction(
          id: $0.id,
          summary: boundedMetadata($0.summary),
          parameters: parameters,
          inputFields: inputFields,
          inputTypes: boundedKinds(
            parameters: parameters,
            kinds: $0.inputTypes
          ),
          inputDefaults: safeInputDefaults(
            parameters: parameters,
            kinds: $0.inputTypes,
            defaults: $0.inputDefaults
          ),
          inputChoices: boundedInputChoices(
            parameters: parameters,
            choices: $0.inputChoices
          ),
          mutating: $0.mutating,
          requiredCapabilityIDs: Array(
            $0.requiredCapabilities.map(\.rawValue).sorted().prefix(
              Self.maximumManagementCapabilities
            )
          ),
          scope: $0.scope.rawValue,
          result: boundedKinds($0.result),
          usingOperationID: boundedManagementOperationID($0.usingOperationID)
        )
      },
      views: management.views.prefix(maximumFields).map {
        NativeManagementView(
          id: $0.id,
          summary: boundedMetadata($0.summary),
          source: boundedMetadata($0.source),
          scope: $0.scope.rawValue,
          result: boundedKinds($0.result),
          resultSchema: boundedManagementResultSchema($0.resultSchema)
        )
      },
      notifications: management.notifications.prefix(maximumFields).map {
        NativeManagementReport(
          type: $0.type,
          summary: boundedMetadata($0.summary),
          maximumTitleCharacters: min(
            $0.maximumTitleCharacters,
            Self.maximumReportTitleCharacters
          ),
          maximumBodyCharacters: min(
            $0.maximumBodyCharacters,
            Self.maximumReportBodyCharacters
          ),
          maximumPayloadBytes: $0.maximumPayloadBytes.map {
            min($0, Self.maximumReportPayloadBytes)
          },
          payload: boundedKinds($0.payload)
        )
      },
      presentation: management.presentation.map(NativeManagementPresentation.init)
    )
  }

  /// Metadata defaults are declaration data, not source configuration. The
  /// UI may use only simple bounded defaults. Actual raw credential contents
  /// are never projected; local Web may show ordinary path configuration so
  /// the user can reopen and edit the saved value.
  private func safeDefault(
    _ value: JSONValue?,
    kind: ManagementFieldKind,
    control: ManagementFieldControl? = nil,
    maximumCharacters: Int = 512
  ) -> JSONValue? {
    guard kind != .secret, let value else { return nil }
    switch value {
    case .string(let text):
      guard text.count <= maximumCharacters else { return nil }
      return .string(text)
    case .number(let number) where number.isFinite:
      return .number(number)
    case .bool(let flag):
      return .bool(flag)
    case .array(let values) where control == .list:
      guard values.count <= Self.maximumManagementChoices else { return nil }
      let safeValues = values.compactMap {
        safeDefault(
          $0,
          kind: kind,
          maximumCharacters: maximumCharacters
        )
      }
      guard safeValues.count == values.count else { return nil }
      return .array(safeValues)
    case .array, .object, .null:
      return nil
    default:
      return nil
    }
  }

  /// Resolves a management field for a human form without conflating a
  /// package declaration default with the value stored on this exact source.
  /// The source's credential handles are presence markers only: their values
  /// are never allowed to cross the Web boundary.
  private func resolvedManagementValue(
    for field: ManagementField,
    configuration: [String: JSONValue],
    credentialHandles: [String: String],
    credentialSource: String? = nil,
    localConfiguration: [String: JSONValue]?,
    inheritsFromGeneral: Bool
  ) -> (
    current: JSONValue?,
    effective: JSONValue?,
    source: String,
    credentialSource: String?
  ) {
    let hasCredential = credentialHandles[field.id] != nil
    // Callers that only have one configuration map are legacy/direct-object
    // callers; that map is the current local value. Inventory forks pass an
    // explicit override map so untouched fields can be marked inherited.
    let local = localConfiguration ?? configuration
    let hasLocalValue = local.keys.contains(field.id)
    let localValue = local[field.id]
    let inheritedValue =
      inheritsFromGeneral && !hasLocalValue
      ? configuration[field.id]
      : nil
    let isRestricted = field.kind == .secret
    if isRestricted {
      let safeCredentialSource =
        credentialSource
        ?? (hasCredential ? "local" : "absent")
      let valueSource: String
      switch safeCredentialSource {
      case "general": valueSource = "inherited_from_general"
      case "local": valueSource = "redacted"
      default: valueSource = "absent"
      }
      return (
        nil,
        nil,
        valueSource,
        safeCredentialSource
      )
    }
    let resolved = field.resolved(
      storedValue: localValue,
      inheritedValue: inheritedValue,
      hasStoredValue: hasLocalValue
    )
    let current = resolved.currentValue.flatMap {
      safeDefault(
        $0,
        kind: field.kind,
        control: field.control,
        maximumCharacters: Self.maximumCurrentCharacters
      )
    }
    let effective = resolved.effectiveValue.flatMap {
      safeDefault(
        $0,
        kind: field.kind,
        control: field.control,
        maximumCharacters: Self.maximumCurrentCharacters
      )
    }
    return (
      current,
      effective,
      resolved.source.rawValue,
      nil
    )
  }

  /// Returns only safe, human-readable credential origin metadata. This map
  /// reports the persisted mode even when General is presently empty (so a
  /// client can distinguish “inherit, but not configured yet” from “cleared”);
  /// the effective handle map is intentionally not serialized and the opaque
  /// handles themselves never enter a Web DTO.
  private func credentialSourceMap(
    for source: InventoryObjectRecord,
    fields: [ManagementField],
    effectiveHandles: [String: String]
  ) -> [String: String] {
    var result: [String: String] = [:]
    for field in fields where field.kind == .secret {
      let sourceValue: String
      if source.credentialHandles[field.id] != nil {
        sourceValue = "local"
      } else if source.isFork {
        switch source.credentialInheritance[field.id] {
        case .inherited:
          sourceValue = "general"
        case .cleared:
          sourceValue = "cleared"
        case nil:
          // An absent mode is the legacy isolated-fork representation. Do
          // not imply that it can use the current General secret.
          sourceValue = "absent"
        }
      } else if effectiveHandles[field.id] != nil {
        sourceValue = "local"
      } else {
        sourceValue = "absent"
      }
      result[field.id] = sourceValue
    }
    return result
  }

  /// The editor is selected explicitly by full ID. Its values are never part
  /// of a list response or a cached presence, notification or object row.
  public func profileEditor(agentID: String) throws -> NativeAgentProfileEditor? {
    guard InventoryIdentity.isValid(agentID) else { return nil }
    return try withReadContext { context in
      guard let record = try context.agentStore().document.agents.first(where: { $0.id == agentID })
      else { return nil }
      return NativeAgentProfileEditor(
        agentID: agentID, profileValues: safeProfileValues(record.profile))
    }
  }

  /// Only editable metadata is projected. Local directories, credential
  /// references, URL parameters and provider state stay on the host.
  private func safeProfileValues(_ profile: AIProfile?) -> [String: String]? {
    guard let profile else { return nil }
    var values: [String: String] = [
      "adapter": boundedMetadata(profile.adapterID),
      "model": boundedMetadata(profile.model),
      "name": boundedMetadata(profile.name),
    ]
    if let endpoint = profile.endpoint,
      endpoint.count <= 2_048,
      let url = URL(string: endpoint),
      let scheme = url.scheme?.lowercased(),
      ["http", "https"].contains(scheme),
      let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.fragment == nil, url.query == nil
    {
      values["endpoint"] = endpoint
    }
    if let temperature = profile.temperature, temperature.isFinite {
      values["temperature"] = String(temperature)
    }
    if let maximum = profile.maximumOutputTokens {
      values["max-output-tokens"] = String(maximum)
    }
    if let reasoning = profile.reasoningEffort {
      values["reasoning"] = boundedMetadata(reasoning)
    }
    if let tier = profile.serviceTier {
      values["service-tier"] = boundedMetadata(tier)
    }
    return values
  }

  private func safeInputDefaults(
    parameters: [String],
    kinds: [String: ManagementFieldKind],
    defaults: [String: JSONValue]
  ) -> [String: JSONValue] {
    Dictionary(
      uniqueKeysWithValues: parameters.compactMap { parameter in
        guard let kind = kinds[parameter],
          let value = safeDefault(defaults[parameter], kind: kind)
        else { return nil }
        return (parameter, value)
      }
    )
  }

  private func boundedInputChoices(
    parameters: [String],
    choices: [String: [String]]
  ) -> [String: [String]] {
    Dictionary(
      uniqueKeysWithValues: parameters.compactMap { parameter in
        guard let values = choices[parameter] else { return nil }
        return (parameter, boundedChoices(values))
      }
    )
  }

  private func boundedChoices(_ values: [String]) -> [String] {
    values.prefix(Self.maximumManagementChoices).map {
      boundedMetadata($0, limit: 256)
    }
  }

  private func boundedCompletion(
    _ completion: ManagementCompletion?
  ) -> NativeManagementCompletion? {
    guard let completion else { return nil }
    return NativeManagementCompletion(
      minimumCharacters: min(max(0, completion.minimumCharacters), Self.maximumCurrentCharacters),
      maximumSuggestions: min(max(1, completion.maximumSuggestions), Self.maximumManagementChoices),
      caseSensitive: completion.caseSensitive
    )
  }

  private func boundedKinds(
    parameters: [String],
    kinds: [String: ManagementFieldKind]
  ) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: parameters.compactMap { parameter in
        kinds[parameter].map { (parameter, $0.rawValue) }
      }
    )
  }

  private func boundedKinds(_ kinds: [String: ManagementFieldKind]) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: kinds.keys.sorted().prefix(Self.maximumManagementResults).compactMap {
        guard let kind = kinds[$0], kind != .secret else { return nil }
        return ($0, kind.rawValue)
      }
    )
  }

  /// Forwards the SDK's structured view result contract only when the
  /// complete declaration remains safe and within the Web projection's
  /// independent size/depth bounds. The SDK rejects secret result schemas;
  /// repeating that guard here keeps this boundary safe if a value was
  /// constructed in memory by a host adapter.
  private func boundedManagementResultSchema(
    _ schema: ManagementValueSchema?
  ) -> ManagementValueSchema? {
    guard let schema else { return nil }
    return boundedManagementResultSchema(schema, depth: 0)
  }

  private func boundedManagementResultSchema(
    _ schema: ManagementValueSchema,
    depth: Int
  ) -> ManagementValueSchema? {
    guard depth <= Self.maximumManagementSchemaDepth else { return nil }
    switch schema {
    case .scalar(let kind):
      guard kind != .secret else { return nil }
      return .scalar(kind)
    case .object(let fields):
      guard fields.count <= Self.maximumManagementResults else { return nil }
      var bounded: [String: ManagementValueSchema] = [:]
      bounded.reserveCapacity(fields.count)
      for key in fields.keys.sorted() {
        guard !key.isEmpty, key.count <= 128,
          let value = fields[key],
          let safeValue = boundedManagementResultSchema(value, depth: depth + 1)
        else { return nil }
        bounded[key] = safeValue
      }
      return .object(bounded)
    case .array(let element):
      guard let safeElement = boundedManagementResultSchema(element, depth: depth + 1)
      else { return nil }
      return .array(safeElement)
    }
  }

  private func boundedManagementOperationID(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.count <= 128,
      value.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) })
    else { return nil }
    return value
  }

  private func boundedMetadata(_ value: String, limit: Int? = nil) -> String {
    String(value.prefix(limit ?? Self.maximumMetadataCharacters))
  }

  private func lifecycleObjects(
    for source: UserAgentRecord,
    runtime: WorldRuntime
  ) throws -> [NativeAgentLifecycleObject] {
    let roles = [
      ("backpack", "Backpack", source.genesis.backpack),
      ("wallet", "Wallet", source.genesis.wallet),
      ("eye", "Eye", source.genesis.eye),
      ("scratchpad", "Scratchpad", source.genesis.scratchpad),
      ("messenger", "Messenger", source.genesis.messenger),
      ("calculator", "Calculator", source.genesis.calculator),
    ]
    return try roles.compactMap { role, label, id in
      guard let object = runtime.harness.findObject(id) else { return nil }
      return NativeAgentLifecycleObject(
        role: role,
        label: label,
        id: object.hash,
        name: object.name,
        visual: try StableVisualIdentity.snapshot(for: object.hash)
      )
    }
  }

  private func holdingSlots(for agent: Agent) throws -> [NativeAgentHoldingSlot] {
    try HoldingNumber.allCases.map { holdingNumber in
      let object = agent.holdings[holdingNumber]
      return NativeAgentHoldingSlot(
        slot: holdingNumber.rawValue,
        objectID: object?.hash,
        name: object?.name,
        visual: try object.map { try StableVisualIdentity.snapshot(for: $0.hash) }
      )
    }
  }

  /// The browser only learns that bounded work is waiting for an active
  /// agent. Notification title, body, sender, priority, source identity, and
  /// all AI-profile details remain inside the world runtime.
  private func notificationSummary(for agent: Agent) -> NativeAgentNotificationSummary {
    let unreadCount = min(agent.pendingBroadcasts.count, Self.maximumUnreadNotifications)
    return NativeAgentNotificationSummary(
      unreadCount: unreadCount,
      canRetry: agent.isInWorld && agent.aiProfile != nil && unreadCount > 0
    )
  }

  private func managementSummary(
    for management: ObjectManagementInterface
  ) -> NativeManagementSummary {
    NativeManagementSummary(
      fieldCount: min(management.fields.count, maximumFields),
      actionCount: min(management.actions.count, maximumFields),
      viewCount: min(management.views.count, maximumFields)
    )
  }

  private struct TemplatePlacementResult {
    let placements: [NativeTemplatePlacementRow]
    let issues: [WebProjectionIssue]
  }

  private func templatePlacements(
    for definition: WorldTemplateDefinition
  ) -> TemplatePlacementResult {
    var issues: [WebProjectionIssue] = []
    let allRows = definition.components.flatMap { component in
      var rows = [
        NativeTemplatePlacementRow(
          componentKey: component.key,
          kind: "root",
          id: "root",
          displayName: component.inventoryName,
          parentID: nil,
          requestedCoordinate: WorldCoordinateSnapshot(component.coordinate)
        )
      ]
      let manifest: ObjectPackageManifest?
      do {
        manifest = try templateManifestLoader(component.packageID)
      } catch {
        // The component root and its declared object keys remain useful even
        // when the optional built-in manifest cannot be read. Keep the
        // fallback rows below, and expose only a bounded public issue.
        manifest = nil
        issues.append(
          WebProjectionIssue(
            code: "template_package_unavailable",
            scope: "template_component",
            subjectID: component.packageID
          )
        )
      }
      let definitions =
        manifest?.ownedObjects.filter { component.ownedObjectKeys.contains($0.id) }
        ?? []
      rows += definitions.map {
        NativeTemplatePlacementRow(
          componentKey: component.key,
          kind: "owned",
          id: $0.id,
          displayName: $0.object.name,
          parentID: $0.parent,
          requestedCoordinate: WorldCoordinateSnapshot($0.coordinate)
        )
      }
      let known = Set(definitions.map(\.id))
      rows += component.ownedObjectKeys.filter { !known.contains($0) }.map {
        NativeTemplatePlacementRow(
          componentKey: component.key,
          kind: "owned",
          id: $0,
          displayName: $0,
          parentID: "root",
          requestedCoordinate: nil
        )
      }
      return rows
    }
    return TemplatePlacementResult(
      placements: allRows,
      issues: issues
    )
  }

  private func uniqueAvailableManifests(
    _ manifests: [ObjectPackageManifest]
  ) -> [ObjectPackageManifest] {
    var unique: [String: ObjectPackageManifest] = [:]
    for manifest in manifests {
      let key = "\(manifest.id)\u{0}\(manifest.version)"
      unique[key] = manifest
    }
    return unique.values.sorted {
      if $0.displayName != $1.displayName { return $0.displayName < $1.displayName }
      if $0.id != $1.id { return $0.id < $1.id }
      return $0.version < $1.version
    }
  }

  /// Performs one bounded, recovery-aware read transaction. Store instances
  /// are loaded on demand so an independent projection does not fail merely
  /// because an unrelated store is unavailable. The lock remains retained by
  /// the context for the complete duration of the projection.
  private func withReadContext<Value>(
    _ body: (ProductReadContext) throws -> Value
  ) throws -> Value {
    let context = try ProductReadContext(layout: layout)
    return try body(context)
  }

  private func settingsGroupID(for key: ConfigurationKey) -> String {
    switch key {
    case .agentMaximumActionsPerResponse: "agents"
    case .runtime: "runtime"
    case .console: "console"
    case .presentation: "presentation"
    }
  }

  private func settingsGroupLabel(_ id: String) -> String {
    switch id {
    case "agents": "Agents"
    case "runtime": "Runtime"
    case "console": "Console"
    default: "Presentation"
    }
  }

  private static func clamped(_ value: Int, upper: Int) -> Int {
    max(1, min(value, upper))
  }
}

public struct NativeAgentManagerSnapshot: Codable, Equatable, Sendable {
  public let agents: [NativeAgentRow]
  public let count: Int
  public let page: WebCatalogPage?
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case agents, count, availability, page
  }

  public init(
    agents: [NativeAgentRow],
    count: Int,
    page: WebCatalogPage? = nil,
    availability: WebProjectionAvailability = .ready
  ) {
    self.agents = agents
    self.count = count
    self.page = page
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    agents = try container.decode([NativeAgentRow].self, forKey: .agents)
    count = try container.decode(Int.self, forKey: .count)
    page = try container.decodeIfPresent(WebCatalogPage.self, forKey: .page)
    availability =
      try container.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }

}

public struct NativeAgentProfileEditor: Codable, Equatable, Sendable {
  public let agentID: String
  public let profileValues: [String: String]?
}

public struct NativeAgentRow: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let maximumActionsPerResponse: Int
  public let hasProfile: Bool
  /// Decode-only compatibility for older clients. New list projections
  /// always omit the profile. See NativeAgentProfileEditor.
  public let profileValues: [String: String]?
  public let worldAssignment: NativeAgentAssignment?
  public let activePresence: NativeAgentPresence?
  /// Safe queue state for an explicit `agentRetry` control. This does not
  /// expose an event's content, source, sender, priority, or profile.
  public let notifications: NativeAgentNotificationSummary
  public let visual: WorldVisualIdentitySnapshot
  public let createdAt: Date
  public let updatedAt: Date
}

public struct NativeAgentAssignment: Codable, Equatable, Sendable {
  public let worldID: String
  public let assignedAt: Date
  public let worldName: String?
}

public struct NativeAgentPresence: Codable, Equatable, Sendable {
  public let isActive: Bool
  public let worldID: String
  public let worldName: String?
  public let containerID: String
  public let coordinate: WorldCoordinateSnapshot
  public let equipment: [NativeAgentEquipment]
  public let equipmentCount: Int
  public let lifecycle: [NativeAgentLifecycleObject]
  public let holdings: [NativeAgentHoldingSlot]
  public let primaryHoldingID: String?
  public let notifications: NativeAgentNotificationSummary
}

/// A content-free, bounded notification queue summary. `canRetry` means the
/// exact active runtime agent has an attached profile and unread work queued;
/// hosts still invoke the canonical agent retry capability rather than
/// interpreting or acknowledging queue entries themselves.
public struct NativeAgentNotificationSummary: Codable, Equatable, Sendable {
  public let unreadCount: Int
  public let canRetry: Bool

  public static let none = NativeAgentNotificationSummary(unreadCount: 0, canRetry: false)
}

public struct NativeAgentEquipment: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let visual: WorldVisualIdentitySnapshot
}

/// The six safe, user-visible lifecycle objects created with an agent. A
/// lifecycle entry is emitted only when the exact object exists in the loaded
/// canonical world runtime; no messages, notes, wallet balances, or state are
/// included.
public struct NativeAgentLifecycleObject: Codable, Equatable, Sendable {
  public let role: String
  public let label: String
  public let id: String
  public let name: String
  public let visual: WorldVisualIdentitySnapshot
}

/// All four holding slots are represented to distinguish an empty slot from
/// a loaded but non-primary slot. Object content and state remain private.
public struct NativeAgentHoldingSlot: Codable, Equatable, Sendable {
  public let slot: Int
  public let objectID: String?
  public let name: String?
  public let visual: WorldVisualIdentitySnapshot?
}

public struct NativeInventorySnapshot: Codable, Equatable, Sendable {
  public let folders: [NativeInventoryFolderRow]
  public let sources: [NativeInventorySourceRow]
  /// World navigation groups. General sources are deliberately not repeated
  /// here; each row represents one exact world and its direct/forked sources.
  public let worlds: [NativeInventoryWorldRow]
  public let counts: NativeInventoryCounts
  public let page: WebCatalogPage?
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case folders, sources, worlds, counts, availability, page
  }

  public init(
    folders: [NativeInventoryFolderRow],
    sources: [NativeInventorySourceRow],
    worlds: [NativeInventoryWorldRow] = [],
    counts: NativeInventoryCounts,
    page: WebCatalogPage? = nil,
    availability: WebProjectionAvailability = .ready
  ) {
    self.folders = folders
    self.sources = sources
    self.worlds = worlds
    self.counts = counts
    self.page = page
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Older snapshots carried an explicit folder tree.  It is no longer a
    // human-facing Web surface, but accepting it here keeps a cached legacy
    // response readable while the canonical encoder omits it.
    folders = try container.decodeIfPresent([NativeInventoryFolderRow].self, forKey: .folders) ?? []
    sources = try container.decode([NativeInventorySourceRow].self, forKey: .sources)
    worlds = try container.decodeIfPresent([NativeInventoryWorldRow].self, forKey: .worlds) ?? []
    counts = try container.decode(NativeInventoryCounts.self, forKey: .counts)
    page = try container.decodeIfPresent(WebCatalogPage.self, forKey: .page)
    availability =
      try container.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    // General and World are the canonical Inventory navigation groups.  The
    // former folder tree remains decode-only compatibility data.
    try container.encode(sources, forKey: .sources)
    try container.encode(worlds, forKey: .worlds)
    try container.encode(counts, forKey: .counts)
    try container.encodeIfPresent(page, forKey: .page)
    try container.encode(availability, forKey: .availability)
  }
}

/// One world-level navigation group in Inventory. The world itself is not an
/// Inventory object; this row is only the stable grouping key used by the Web
/// sidebar to show direct installations and forks together.
public struct NativeInventoryWorldRow: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let sourceCount: Int

  public init(id: String, name: String, sourceCount: Int) {
    self.id = id
    self.name = name
    self.sourceCount = max(0, sourceCount)
  }
}

public struct NativeInventoryFolderRow: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let parentID: String?
  public let sourceCount: Int
}

/// A safe, bounded view of the definition graph behind one Inventory source.
/// The composition deliberately exposes only stable node identity and human
/// labels; package/artifact implementation metadata stays out of the human
/// contract. Owned children remain inside this source composition and are not
/// projected as independent General cards.
public struct NativeInventoryCompositionNode: Codable, Equatable, Sendable {
  public let nodeKey: String
  public let title: String
  public let summary: String
  public let parentNodeKey: String?
  public let kind: String

  private enum CodingKeys: String, CodingKey {
    case nodeKey, title, summary, parentNodeKey, kind
  }

  public init(
    nodeKey: String,
    title: String,
    summary: String = "",
    parentNodeKey: String? = nil,
    kind: String = "owned"
  ) {
    self.nodeKey = String(nodeKey.prefix(128))
    self.title = String(title.prefix(256))
    self.summary = String(summary.prefix(1_024))
    self.parentNodeKey = parentNodeKey.map { String($0.prefix(128)) }
    self.kind = kind == "source" ? "source" : "owned"
  }
}

public struct NativeInventorySourceRow: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let folderID: String
  public let packageID: String
  public let packageVersion: String
  public let packageHash: String
  public let revision: Int
  public let configurationFieldIDs: [String]
  public let credentialFieldIDs: [String]
  public let requestedCapabilityIDs: [String]
  public let grantedCapabilityIDs: [String]
  public let readiness: NativeInventoryReadiness
  public let management: NativeManagementContract
  /// Root plus definition-owned child nodes. Children are composition of this
  /// source, never separate Inventory records.
  public let composition: [NativeInventoryCompositionNode]
  public let partPage: WebCatalogPage?
  /// Explicit Inventory navigation scope (`general` or `world`).
  public let scope: String
  /// Explicit source origin (`general`, `world_direct`, or
  /// `forked_from_general`). This is a projection of durable lineage, not a
  /// label inferred from package metadata.
  public let origin: String
  public let worldID: String?
  public let parentSourceID: String?
  public let inheritsFromGeneral: Bool
  public let worldBindingID: String?
  /// Immutable source fork lineage. Source configuration, credentials, and
  /// management state are intentionally excluded.
  public let forkProvenance: NativeInventoryForkProvenance?
  public let templateSource: NativeTemplateSourceReference?
  public let visual: WorldVisualIdentitySnapshot
  public let updatedAt: Date

  /// Canonical Inventory wire keys. Package identity is retained only in the
  /// compatibility storage below; it is deliberately absent from this DTO's
  /// encoded Web contract.
  private enum CodingKeys: String, CodingKey {
    case id, name, folderID, revision
    case configurationFieldIDs, credentialFieldIDs, requestedCapabilityIDs
    case grantedCapabilityIDs, readiness, management, composition, partPage, scope, origin, worldID
    case parentSourceID, inheritsFromGeneral, worldBindingID, forkProvenance
    case templateSource, visual, updatedAt
  }

  /// Older cached snapshots included package identity. Accept those keys on
  /// decode so a client can upgrade without losing the rest of its snapshot,
  /// but never emit them again.
  private enum LegacyCodingKeys: String, CodingKey {
    case id, name, folderID, packageID, packageVersion, packageHash, revision
    case configurationFieldIDs, credentialFieldIDs, requestedCapabilityIDs
    case grantedCapabilityIDs, readiness, management, composition, partPage, scope, origin, worldID
    case parentSourceID, inheritsFromGeneral, worldBindingID, forkProvenance
    case templateSource, visual, updatedAt
  }

  public init(
    id: String,
    name: String,
    folderID: String,
    packageID: String,
    packageVersion: String,
    packageHash: String,
    revision: Int,
    configurationFieldIDs: [String],
    credentialFieldIDs: [String],
    requestedCapabilityIDs: [String],
    grantedCapabilityIDs: [String],
    readiness: NativeInventoryReadiness,
    management: NativeManagementContract,
    composition: [NativeInventoryCompositionNode] = [],
    partPage: WebCatalogPage? = nil,
    worldBindingID: String? = nil,
    forkProvenance: NativeInventoryForkProvenance? = nil,
    templateSource: NativeTemplateSourceReference? = nil,
    visual: WorldVisualIdentitySnapshot,
    updatedAt: Date,
    scope: String = "general",
    origin: String = "general",
    worldID: String? = nil,
    parentSourceID: String? = nil,
    inheritsFromGeneral: Bool = false
  ) {
    self.id = id
    self.name = name
    self.folderID = folderID
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.packageHash = packageHash
    self.revision = revision
    self.configurationFieldIDs = configurationFieldIDs
    self.credentialFieldIDs = credentialFieldIDs
    self.requestedCapabilityIDs = requestedCapabilityIDs
    self.grantedCapabilityIDs = grantedCapabilityIDs
    self.readiness = readiness
    self.management = management
    self.composition = Array(composition.prefix(256))
    self.partPage = partPage
    self.scope = scope
    self.origin = origin
    self.worldID = worldID ?? worldBindingID
    self.parentSourceID = parentSourceID ?? forkProvenance?.parentSourceID
    self.inheritsFromGeneral = inheritsFromGeneral
    self.worldBindingID = worldBindingID
    self.forkProvenance = forkProvenance
    self.templateSource = templateSource
    self.visual = visual
    self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: LegacyCodingKeys.self)
    let worldBindingID = try values.decodeIfPresent(String.self, forKey: .worldBindingID)
    let forkProvenance = try values.decodeIfPresent(
      NativeInventoryForkProvenance.self,
      forKey: .forkProvenance
    )
    let inferredScope = worldBindingID == nil ? "general" : "world"
    let inferredOrigin: String
    if forkProvenance != nil {
      inferredOrigin = "forked_from_general"
    } else if worldBindingID != nil {
      inferredOrigin = "world_direct"
    } else {
      inferredOrigin = "general"
    }
    self.init(
      id: try values.decode(String.self, forKey: .id),
      name: try values.decode(String.self, forKey: .name),
      folderID: try values.decodeIfPresent(String.self, forKey: .folderID)
        ?? InventoryFolderIdentity.rootID,
      // Package identity was part of the old Inventory wire shape.  Keep it
      // available to compatibility decoders and internal callers, but allow
      // the canonical object-oriented wire shape to omit implementation
      // metadata entirely.
      packageID: try values.decodeIfPresent(String.self, forKey: .packageID) ?? "",
      packageVersion: try values.decodeIfPresent(String.self, forKey: .packageVersion) ?? "",
      packageHash: try values.decodeIfPresent(String.self, forKey: .packageHash) ?? "",
      revision: try values.decode(Int.self, forKey: .revision),
      configurationFieldIDs: try values.decode([String].self, forKey: .configurationFieldIDs),
      credentialFieldIDs: try values.decode([String].self, forKey: .credentialFieldIDs),
      requestedCapabilityIDs: try values.decode([String].self, forKey: .requestedCapabilityIDs),
      grantedCapabilityIDs: try values.decode([String].self, forKey: .grantedCapabilityIDs),
      readiness: try values.decode(NativeInventoryReadiness.self, forKey: .readiness),
      management: try values.decode(NativeManagementContract.self, forKey: .management),
      composition: try values.decodeIfPresent(
        [NativeInventoryCompositionNode].self,
        forKey: .composition
      ) ?? [],
      partPage: try values.decodeIfPresent(WebCatalogPage.self, forKey: .partPage),
      worldBindingID: worldBindingID,
      forkProvenance: forkProvenance,
      templateSource: try values.decodeIfPresent(
        NativeTemplateSourceReference.self,
        forKey: .templateSource
      ),
      visual: try values.decode(WorldVisualIdentitySnapshot.self, forKey: .visual),
      updatedAt: try values.decode(Date.self, forKey: .updatedAt),
      scope: try values.decodeIfPresent(String.self, forKey: .scope) ?? inferredScope,
      origin: try values.decodeIfPresent(String.self, forKey: .origin) ?? inferredOrigin,
      worldID: try values.decodeIfPresent(String.self, forKey: .worldID) ?? worldBindingID,
      parentSourceID: try values.decodeIfPresent(String.self, forKey: .parentSourceID)
        ?? forkProvenance?.parentSourceID,
      inheritsFromGeneral: try values.decodeIfPresent(Bool.self, forKey: .inheritsFromGeneral)
        ?? false
    )
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(name, forKey: .name)
    // Folder identity is retained in memory for legacy callers, but the
    // canonical Inventory projection is organized by General/World scope.
    // Do not serialize the implementation-only folder field.
    // Do not expose package lineage in the canonical Inventory projection.
    // The stored values remain available above solely so old clients can
    // decode their snapshots and internal readiness checks remain intact.
    try values.encode(revision, forKey: .revision)
    try values.encode(configurationFieldIDs, forKey: .configurationFieldIDs)
    try values.encode(credentialFieldIDs, forKey: .credentialFieldIDs)
    try values.encode(requestedCapabilityIDs, forKey: .requestedCapabilityIDs)
    try values.encode(grantedCapabilityIDs, forKey: .grantedCapabilityIDs)
    try values.encode(readiness, forKey: .readiness)
    try values.encode(management, forKey: .management)
    try values.encode(composition, forKey: .composition)
    try values.encodeIfPresent(partPage, forKey: .partPage)
    try values.encode(scope, forKey: .scope)
    try values.encode(origin, forKey: .origin)
    try values.encodeIfPresent(worldID, forKey: .worldID)
    try values.encodeIfPresent(parentSourceID, forKey: .parentSourceID)
    try values.encode(inheritsFromGeneral, forKey: .inheritsFromGeneral)
    try values.encodeIfPresent(worldBindingID, forKey: .worldBindingID)
    try values.encodeIfPresent(forkProvenance, forKey: .forkProvenance)
    try values.encodeIfPresent(templateSource, forKey: .templateSource)
    try values.encode(visual, forKey: .visual)
    try values.encode(updatedAt, forKey: .updatedAt)
  }
}

/// Canonical provenance for a world-bound Inventory fork. The parent remains
/// an exact Inventory source identity; this projection never infers lineage
/// from package names, folders, or display labels.
public struct NativeInventoryForkProvenance: Codable, Equatable, Sendable {
  public let parentSourceID: String
  public let parentRevision: Int
  public let forkedAt: Date
}

public struct NativeInventoryReadiness: Codable, Equatable, Sendable {
  public let isReady: Bool
  public let missingConfigurationFieldIDs: [String]
  public let missingCredentialFieldIDs: [String]
  public let missingCapabilityIDs: [String]
}

public struct NativeTemplateSourceReference: Codable, Equatable, Sendable {
  public let templateID: String
  public let templateVersion: String
  public let componentKey: String
}

public struct NativeInventoryCounts: Codable, Equatable, Sendable {
  public let folders: Int
  public let sources: Int
  public let readySources: Int

  private enum CodingKeys: String, CodingKey {
    case folders, sources, readySources
  }

  public init(folders: Int, sources: Int, readySources: Int) {
    self.folders = max(0, folders)
    self.sources = max(0, sources)
    self.readySources = max(0, readySources)
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    // `folders` is a legacy decode-only field.  Canonical responses use only
    // source counts and scope groups.
    folders = try values.decodeIfPresent(Int.self, forKey: .folders) ?? 0
    sources = try values.decode(Int.self, forKey: .sources)
    readySources = try values.decode(Int.self, forKey: .readySources)
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(sources, forKey: .sources)
    try values.encode(readySources, forKey: .readySources)
  }
}

public struct NativeManagementContract: Codable, Equatable, Sendable {
  public let fields: [NativeManagementField]
  public let actions: [NativeManagementAction]
  public let views: [NativeManagementView]
  /// Canonical human-facing notifications. The old `reports` spelling is
  /// accepted only while decoding older Web snapshots.
  public let notifications: [NativeManagementReport]
  /// The generic Object SDK's host-neutral layout hint. This is additive so
  /// older clients can keep rendering actions and views while newer clients
  /// can compose context, navigation, collection, detail, and composer
  /// regions without object-specific dispatch.
  public let presentation: NativeManagementPresentation?

  @available(*, deprecated, renamed: "notifications")
  public var reports: [NativeManagementReport] { notifications }

  private enum CodingKeys: String, CodingKey {
    case fields, actions, views, notifications, reports, presentation
  }

  public init(
    fields: [NativeManagementField],
    actions: [NativeManagementAction],
    views: [NativeManagementView],
    notifications: [NativeManagementReport] = [],
    reports: [NativeManagementReport] = [],
    presentation: NativeManagementPresentation? = nil
  ) {
    self.fields = fields
    self.actions = actions
    self.views = views
    self.notifications = notifications.isEmpty ? reports : notifications
    self.presentation = presentation
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    fields = try values.decode([NativeManagementField].self, forKey: .fields)
    actions = try values.decode([NativeManagementAction].self, forKey: .actions)
    views = try values.decode([NativeManagementView].self, forKey: .views)
    notifications =
      try values.decodeIfPresent(
        [NativeManagementReport].self,
        forKey: .notifications
      ) ?? (try values.decodeIfPresent([NativeManagementReport].self, forKey: .reports) ?? [])
    presentation = try values.decodeIfPresent(
      NativeManagementPresentation.self,
      forKey: .presentation
    )
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(fields, forKey: .fields)
    try values.encode(actions, forKey: .actions)
    try values.encode(views, forKey: .views)
    try values.encode(notifications, forKey: .notifications)
    try values.encodeIfPresent(presentation, forKey: .presentation)
  }
}

/// A bounded Web representation of one generic Object SDK presentation
/// region. The encoded names intentionally match the SDK contract
/// (`view_id`/`action_id`) so CLI and Web consume the same declaration.
public struct NativeManagementRegion: Codable, Equatable, Sendable {
  public let id: String
  public let role: ManagementRegionRole
  public let viewID: String?
  public let actionID: String?

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, role
    case viewID = "view_id"
    case actionID = "action_id"
  }

  /// Builds the safe transport row from an already validated Object SDK
  /// region. Package manifest validation has already run before projection.
  init(_ region: ManagementRegion) {
    id = region.id
    role = region.role
    viewID = region.viewID
    actionID = region.actionID
  }

  /// Public construction is useful for host-side adapters and tests, but it
  /// still applies the same SDK identifier and binding rules as a manifest.
  public init(
    id: String,
    role: ManagementRegionRole,
    viewID: String? = nil,
    actionID: String? = nil
  ) throws {
    let region = ManagementRegion(
      id: id,
      role: role,
      viewID: viewID,
      actionID: actionID
    )
    _ = try ManagementPresentation(regions: [region])
    self.init(region)
  }

  public init(from decoder: Decoder) throws {
    let region = try ManagementRegion(from: decoder)
    try self.init(
      id: region.id,
      role: region.role,
      viewID: region.viewID,
      actionID: region.actionID
    )
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(role, forKey: .role)
    try values.encodeIfPresent(viewID, forKey: .viewID)
    try values.encodeIfPresent(actionID, forKey: .actionID)
  }
}

/// A bounded Web transport of ``ManagementPresentation``. It retains the
/// generic SDK's role uniqueness and maximum-region invariants when decoding
/// untrusted snapshots instead of trusting a browser-provided shape.
public struct NativeManagementPresentation: Codable, Equatable, Sendable {
  public let regions: [NativeManagementRegion]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case regions
  }

  public static let maximumRegions = 8

  public init(_ presentation: ManagementPresentation) {
    regions = presentation.regions.map(NativeManagementRegion.init)
  }

  public init(regions: [NativeManagementRegion] = []) throws {
    guard regions.count <= Self.maximumRegions else {
      throw MikroKhorosError.runtime(
        "web.management_presentation_invalid",
        "management presentation has too many regions"
      )
    }
    let sdkRegions = regions.map {
      ManagementRegion(
        id: $0.id,
        role: $0.role,
        viewID: $0.viewID,
        actionID: $0.actionID
      )
    }
    _ = try ManagementPresentation(regions: sdkRegions)
    self.regions = regions
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownNativeManagementKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management presentation"
    )
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      regions: values.decode([NativeManagementRegion].self, forKey: .regions)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(regions, forKey: .regions)
  }
}

private struct NativeManagementCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int? = nil

  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

private func rejectUnknownNativeManagementKeys(
  from decoder: Decoder,
  allowed: Set<String>,
  context: String
) throws {
  let values = try decoder.container(keyedBy: NativeManagementCodingKey.self)
  let unknown = values.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
  guard unknown.isEmpty else {
    throw DecodingError.dataCorrupted(
      .init(
        codingPath: decoder.codingPath,
        debugDescription: "\(context) has unknown field(s): \(unknown.joined(separator: ", "))"
      )
    )
  }
}

public struct NativeManagementField: Codable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let summary: String
  public let kind: String
  /// Explicit human control from the Object SDK. The Web host must not infer
  /// a picker, long-text editor, list, or navigation control from labels/IDs.
  public let control: String?
  public let required: Bool
  public let deployable: Bool
  /// A bounded package-declared default. This is never the inventory source's
  /// configured value and is omitted for secret fields.
  public let defaultValue: JSONValue?
  /// The persisted value on this exact Inventory source, when safe to expose.
  /// It is deliberately separate from ``defaultValue``.
  public let currentValue: JSONValue?
  /// The value a fresh form should use after applying current source state.
  /// This may be a declaration default when no source value is stored.
  public let effectiveValue: JSONValue?
  /// `stored`, `default`, `redacted`, or `absent`.
  public let valueSource: String?
  /// Safe origin metadata for secret fields. Values are `local`, `general`,
  /// `cleared`, or `absent`; no credential handle or secret content is ever
  /// included. Non-secret fields leave this nil and use `valueSource`.
  public let credentialSource: String?
  /// The declared scalar/repeated value shape. This remains optional on the
  /// Web DTO so older snapshots without typed control metadata still decode.
  public let valueShape: String?
  /// `static` or `dynamic`; hosts must not infer this from labels or ids.
  public let optionSource: String?
  /// Bounded completion metadata for an autocomplete control.
  public let completion: NativeManagementCompletion?
  public let choices: [String]
  public let minimum: Double?
  public let maximum: Double?
  public let minimumCharacters: Int?
  public let maximumCharacters: Int?
}

public struct NativeManagementCompletion: Codable, Equatable, Sendable {
  public let minimumCharacters: Int
  public let maximumSuggestions: Int
  public let caseSensitive: Bool

  public init(
    minimumCharacters: Int,
    maximumSuggestions: Int,
    caseSensitive: Bool
  ) {
    self.minimumCharacters = minimumCharacters
    self.maximumSuggestions = maximumSuggestions
    self.caseSensitive = caseSensitive
  }
}

public struct NativeManagementAction: Codable, Equatable, Sendable {
  public let id: String
  public let summary: String
  /// Declaration order is preserved so hosts can render a predictable typed
  /// form without interpreting a command string.
  public let parameters: [String]
  /// Canonical typed input declarations. The legacy dictionaries below remain
  /// on the wire for old Web clients, but new hosts should render this list.
  public let inputFields: [NativeManagementField]
  public let inputTypes: [String: String]
  /// Safe package-declared defaults only. Source configuration is excluded.
  public let inputDefaults: [String: JSONValue]
  public let inputChoices: [String: [String]]
  public let mutating: Bool
  public let requiredCapabilityIDs: [String]
  public let scope: String
  public let result: [String: String]
  /// Stable host operation identity from the Object SDK. When present, Web
  /// hosts route the exact action through this id instead of deriving an
  /// operation from display text or a client-side command name.
  public let usingOperationID: String?

  private enum CodingKeys: String, CodingKey {
    case id, summary, parameters, inputFields, inputTypes, inputDefaults, inputChoices
    case mutating, requiredCapabilityIDs, scope, result, usingOperationID
  }

  public init(
    id: String,
    summary: String,
    parameters: [String],
    inputFields: [NativeManagementField] = [],
    inputTypes: [String: String],
    inputDefaults: [String: JSONValue],
    inputChoices: [String: [String]],
    mutating: Bool,
    requiredCapabilityIDs: [String],
    scope: String,
    result: [String: String],
    usingOperationID: String? = nil
  ) {
    self.id = id
    self.summary = summary
    self.parameters = parameters
    self.inputFields = inputFields
    self.inputTypes = inputTypes
    self.inputDefaults = inputDefaults
    self.inputChoices = inputChoices
    self.mutating = mutating
    self.requiredCapabilityIDs = requiredCapabilityIDs
    self.scope = scope
    self.result = result
    self.usingOperationID = usingOperationID
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    summary = try values.decode(String.self, forKey: .summary)
    parameters = try values.decode([String].self, forKey: .parameters)
    inputFields =
      try values.decodeIfPresent([NativeManagementField].self, forKey: .inputFields) ?? []
    inputTypes = try values.decode([String: String].self, forKey: .inputTypes)
    inputDefaults = try values.decode([String: JSONValue].self, forKey: .inputDefaults)
    inputChoices = try values.decode([String: [String]].self, forKey: .inputChoices)
    mutating = try values.decode(Bool.self, forKey: .mutating)
    requiredCapabilityIDs = try values.decode([String].self, forKey: .requiredCapabilityIDs)
    scope = try values.decode(String.self, forKey: .scope)
    result = try values.decode([String: String].self, forKey: .result)
    usingOperationID = try values.decodeIfPresent(String.self, forKey: .usingOperationID)
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(summary, forKey: .summary)
    try values.encode(parameters, forKey: .parameters)
    try values.encode(inputFields, forKey: .inputFields)
    try values.encode(inputTypes, forKey: .inputTypes)
    try values.encode(inputDefaults, forKey: .inputDefaults)
    try values.encode(inputChoices, forKey: .inputChoices)
    try values.encode(mutating, forKey: .mutating)
    try values.encode(requiredCapabilityIDs, forKey: .requiredCapabilityIDs)
    try values.encode(scope, forKey: .scope)
    try values.encode(result, forKey: .result)
    try values.encodeIfPresent(usingOperationID, forKey: .usingOperationID)
  }
}

public struct NativeManagementView: Codable, Equatable, Sendable {
  public let id: String
  public let summary: String
  public let source: String
  public let scope: String
  public let result: [String: String]
  /// Optional structured result contract from the Object SDK. The legacy
  /// flat `result` map remains available for clients that do not understand
  /// this additive field.
  public let resultSchema: ManagementValueSchema?

  private enum CodingKeys: String, CodingKey {
    case id, summary, source, scope, result, resultSchema
  }

  public init(
    id: String,
    summary: String,
    source: String,
    scope: String,
    result: [String: String],
    resultSchema: ManagementValueSchema? = nil
  ) {
    self.id = id
    self.summary = summary
    self.source = source
    self.scope = scope
    self.result = result
    self.resultSchema = resultSchema
  }
}

public struct NativeManagementReport: Codable, Equatable, Sendable {
  public let type: String
  public let summary: String
  public let maximumTitleCharacters: Int
  public let maximumBodyCharacters: Int
  public let maximumPayloadBytes: Int?
  public let payload: [String: String]
}

/// Canonical spelling for the human-facing management declaration. The old
/// report type remains a source-compatibility alias for existing hosts.
public typealias NativeManagementNotification = NativeManagementReport

public struct NativePackagesSnapshot: Codable, Equatable, Sendable {
  public let packages: [NativeAvailablePackageRow]
  public let retainedPackages: [NativeRetainedPackageRow]
  public let counts: NativePackageCounts
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case packages, retainedPackages, counts, availability
  }

  public init(
    packages: [NativeAvailablePackageRow],
    retainedPackages: [NativeRetainedPackageRow],
    counts: NativePackageCounts,
    availability: WebProjectionAvailability = .ready
  ) {
    self.packages = packages
    self.retainedPackages = retainedPackages
    self.counts = counts
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    packages = try container.decode([NativeAvailablePackageRow].self, forKey: .packages)
    retainedPackages = try container.decode(
      [NativeRetainedPackageRow].self,
      forKey: .retainedPackages
    )
    counts = try container.decode(NativePackageCounts.self, forKey: .counts)
    availability =
      try container.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }
}

public struct NativeAvailablePackageRow: Codable, Equatable, Sendable {
  public let id: String
  public let version: String
  public let displayName: String
  public let summary: String
  public let runtime: String
  public let requestedCapabilityIDs: [String]
  public let isInstalled: Bool
  public let management: NativeManagementSummary
}

public struct NativeRetainedPackageRow: Codable, Equatable, Sendable {
  public let id: String
  public let version: String
  public let contentHash: String
  public let displayName: String
  public let summary: String
  public let runtime: String
  public let visible: Bool
  public let installedAt: Date
  public let sourceCount: Int
  public let retainedSourceCount: Int
  public let management: NativeManagementSummary
}

public struct NativeManagementSummary: Codable, Equatable, Sendable {
  public let fieldCount: Int
  public let actionCount: Int
  public let viewCount: Int
}

public struct NativePackageCounts: Codable, Equatable, Sendable {
  public let available: Int
  public let retained: Int
}

public struct NativeTemplatesSnapshot: Codable, Equatable, Sendable {
  public let templates: [NativeTemplateRow]
  public let count: Int
  public let page: WebCatalogPage?
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case templates, count, availability, page
  }

  public init(
    templates: [NativeTemplateRow],
    count: Int,
    page: WebCatalogPage? = nil,
    availability: WebProjectionAvailability = .ready
  ) {
    self.templates = templates
    self.count = count
    self.page = page
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    templates = try container.decode([NativeTemplateRow].self, forKey: .templates)
    count = try container.decode(Int.self, forKey: .count)
    page = try container.decodeIfPresent(WebCatalogPage.self, forKey: .page)
    availability =
      try container.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }
}

public struct NativeTemplateRow: Codable, Equatable, Sendable {
  public let id: String
  public let version: String
  public let displayName: String
  public let summary: String
  public let contentHash: String
  public let trusted: Bool
  /// Human-facing origin metadata.  These fields are optional on decode so
  /// cached responses written before the Built-in/My templates split remain
  /// valid; new projections always provide both values.
  public let origin: String?
  public let isBuiltIn: Bool?
  public let components: [NativeTemplateComponentRow]
  public let placements: [NativeTemplatePlacementRow]
  public let partPage: WebCatalogPage?
  public let componentCount: Int?

  private enum CodingKeys: String, CodingKey {
    case id, version, displayName, summary, contentHash, trusted, origin, isBuiltIn
    case components, placements, partPage, componentCount
  }

  public init(
    id: String,
    version: String,
    displayName: String,
    summary: String,
    contentHash: String,
    trusted: Bool,
    origin: String? = nil,
    isBuiltIn: Bool? = nil,
    components: [NativeTemplateComponentRow],
    placements: [NativeTemplatePlacementRow],
    partPage: WebCatalogPage? = nil,
    componentCount: Int? = nil
  ) {
    self.id = id
    self.version = version
    self.displayName = displayName
    self.summary = summary
    self.contentHash = contentHash
    self.trusted = trusted
    self.origin = origin
    self.isBuiltIn = isBuiltIn
    self.components = components
    self.placements = placements
    self.partPage = partPage
    self.componentCount = componentCount
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    version = try values.decode(String.self, forKey: .version)
    displayName = try values.decode(String.self, forKey: .displayName)
    summary = try values.decode(String.self, forKey: .summary)
    contentHash = try values.decode(String.self, forKey: .contentHash)
    trusted = try values.decodeIfPresent(Bool.self, forKey: .trusted) ?? false
    origin = try values.decodeIfPresent(String.self, forKey: .origin)
    isBuiltIn = try values.decodeIfPresent(Bool.self, forKey: .isBuiltIn)
    components = try values.decode([NativeTemplateComponentRow].self, forKey: .components)
    placements = try values.decode([NativeTemplatePlacementRow].self, forKey: .placements)
    partPage = try values.decodeIfPresent(WebCatalogPage.self, forKey: .partPage)
    componentCount = try values.decodeIfPresent(Int.self, forKey: .componentCount)
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(version, forKey: .version)
    try values.encode(displayName, forKey: .displayName)
    try values.encode(summary, forKey: .summary)
    try values.encode(contentHash, forKey: .contentHash)
    try values.encode(trusted, forKey: .trusted)
    try values.encodeIfPresent(origin, forKey: .origin)
    try values.encodeIfPresent(isBuiltIn, forKey: .isBuiltIn)
    try values.encode(components, forKey: .components)
    try values.encode(placements, forKey: .placements)
    try values.encodeIfPresent(partPage, forKey: .partPage)
    try values.encodeIfPresent(componentCount, forKey: .componentCount)
  }
}

public struct NativeTemplateComponentRow: Codable, Equatable, Sendable {
  public let key: String
  public let packageID: String
  public let packageVersion: String
  public let inventoryName: String
  public let requestedCoordinate: WorldCoordinateSnapshot
  public let ownedObjectKeys: [String]

  /// Canonical template component keys identify the Inventory object directly;
  /// package identity is not part of the Web DTO.
  private enum CodingKeys: String, CodingKey {
    case key, inventoryName, requestedCoordinate, ownedObjectKeys
  }

  /// Decode-only compatibility keys for snapshots written before Inventory
  /// became the human-facing object surface.
  private enum LegacyCodingKeys: String, CodingKey {
    case key, packageID, packageVersion, inventoryName, requestedCoordinate, ownedObjectKeys
  }

  public init(
    key: String,
    packageID: String,
    packageVersion: String,
    inventoryName: String,
    requestedCoordinate: WorldCoordinateSnapshot,
    ownedObjectKeys: [String]
  ) {
    self.key = key
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.inventoryName = inventoryName
    self.requestedCoordinate = requestedCoordinate
    self.ownedObjectKeys = ownedObjectKeys
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: LegacyCodingKeys.self)
    key = try values.decode(String.self, forKey: .key)
    // Package columns belonged to the pre-Inventory template projection.
    // Decode them when an older cached response is supplied, but permit the
    // canonical response to identify a component by its Inventory name/key.
    packageID = try values.decodeIfPresent(String.self, forKey: .packageID) ?? ""
    packageVersion = try values.decodeIfPresent(String.self, forKey: .packageVersion) ?? ""
    inventoryName = try values.decode(String.self, forKey: .inventoryName)
    requestedCoordinate = try values.decode(
      WorldCoordinateSnapshot.self, forKey: .requestedCoordinate)
    ownedObjectKeys = try values.decode([String].self, forKey: .ownedObjectKeys)
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(key, forKey: .key)
    try values.encode(inventoryName, forKey: .inventoryName)
    try values.encode(requestedCoordinate, forKey: .requestedCoordinate)
    try values.encode(ownedObjectKeys, forKey: .ownedObjectKeys)
  }
}

public struct NativeTemplatePlacementRow: Codable, Equatable, Sendable {
  public let componentKey: String
  public let kind: String
  public let id: String
  public let displayName: String
  public let parentID: String?
  public let requestedCoordinate: WorldCoordinateSnapshot?
}

public struct NativeSettingsSnapshot: Codable, Equatable, Sendable {
  public let groups: [NativeSettingsGroup]
  public let currentWorld: NativeCurrentWorld?
  public let status: NativeSettingsStatus
  public let counts: NativeProductCounts
  public let adapters: [NativeAdapterRow]
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case groups, currentWorld, status, counts, adapters, availability
  }

  public init(
    groups: [NativeSettingsGroup],
    currentWorld: NativeCurrentWorld?,
    status: NativeSettingsStatus,
    counts: NativeProductCounts,
    adapters: [NativeAdapterRow],
    availability: WebProjectionAvailability = .ready
  ) {
    self.groups = groups
    self.currentWorld = currentWorld
    self.status = status
    self.counts = counts
    self.adapters = adapters
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    groups = try container.decode([NativeSettingsGroup].self, forKey: .groups)
    currentWorld = try container.decodeIfPresent(NativeCurrentWorld.self, forKey: .currentWorld)
    status = try container.decode(NativeSettingsStatus.self, forKey: .status)
    counts = try container.decode(NativeProductCounts.self, forKey: .counts)
    adapters = try container.decode([NativeAdapterRow].self, forKey: .adapters)
    availability =
      try container.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }
}

/// A bounded host-facing health summary. It exposes neither transport paths
/// nor diagnostics; detailed host output remains an explicit command result.
public struct NativeSettingsStatus: Codable, Equatable, Sendable {
  public let state: String
  public let hasCurrentWorld: Bool
}

public struct NativeSettingsGroup: Codable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let settings: [NativeSettingRow]
}

public struct NativeSettingRow: Codable, Equatable, Sendable {
  public let key: String
  public let label: String
  public let value: String
}

public struct NativeCurrentWorld: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
}

public struct NativeProductCounts: Codable, Equatable, Sendable {
  public let worlds: Int
  public let agents: Int
  public let inventorySources: Int
  public let packages: Int
  public let templates: Int

  private enum CodingKeys: String, CodingKey {
    case worlds, agents, inventorySources, packages, templates
  }

  public init(
    worlds: Int,
    agents: Int,
    inventorySources: Int,
    packages: Int = 0,
    templates: Int
  ) {
    self.worlds = worlds
    self.agents = agents
    self.inventorySources = inventorySources
    self.packages = packages
    self.templates = templates
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    worlds = try values.decode(Int.self, forKey: .worlds)
    agents = try values.decode(Int.self, forKey: .agents)
    inventorySources = try values.decode(Int.self, forKey: .inventorySources)
    packages = try values.decodeIfPresent(Int.self, forKey: .packages) ?? 0
    templates = try values.decode(Int.self, forKey: .templates)
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(worlds, forKey: .worlds)
    try values.encode(agents, forKey: .agents)
    try values.encode(inventorySources, forKey: .inventorySources)
    try values.encode(templates, forKey: .templates)
  }
}

public struct NativeAdapterRow: Codable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let declared: Bool
  public let detected: Bool
  public let status: String?
  public let executable: String?
  public let version: String?
  public let auth: String?
  public let modelSource: String?
  public let models: [String]?
  public let reasoning: [String]?
  public let serviceTiers: [String]?

  public init(
    id: String,
    label: String,
    declared: Bool,
    detected: Bool,
    status: String? = nil,
    executable: String? = nil,
    version: String? = nil,
    auth: String? = nil,
    modelSource: String? = nil,
    models: [String]? = nil,
    reasoning: [String]? = nil,
    serviceTiers: [String]? = nil
  ) {
    self.id = id
    self.label = label
    self.declared = declared
    self.detected = detected
    self.status = status
    self.executable = executable
    self.version = version
    self.auth = auth
    self.modelSource = modelSource
    self.models = models
    self.reasoning = reasoning
    self.serviceTiers = serviceTiers
  }
}
