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
import XCTest

@testable import MikroKhoros
@testable import MikroKhorosCLIKit
@testable import MikroKhorosServices
@testable import MikroKhorosWeb

final class WebCurrentValueTests: XCTestCase {
  private func temporaryRoot(_ label: String) -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-\(label)-\(UUID().uuidString)", isDirectory: true)
  }

  func testManagementProjectionKeepsStoredValueSeparateFromDeclarationDefault() throws {
    let field = try ManagementField(
      id: "maximum-actions",
      label: "Maximum actions per response",
      kind: .integer,
      required: true,
      defaultValue: .number(4)
    )
    let interface = try ObjectManagementInterface(fields: [field])
    let service = WebProjectionService(
      layout: ProductLayout(canonicalRoot: FileManager.default.temporaryDirectory)
    )

    let projected = try XCTUnwrap(
      service.managementContract(
        for: interface,
        configuration: ["maximum-actions": .number(8)]
      ).fields.first
    )
    XCTAssertEqual(projected.defaultValue, .number(4))
    XCTAssertEqual(projected.currentValue, .number(8))
    XCTAssertEqual(projected.effectiveValue, .number(8))
    XCTAssertEqual(projected.valueSource, "stored")
  }

  func testManagementProjectionCarriesGenericPresentationAndRoundTrips() throws {
    let manifest = try FirstPartyPackageCatalog.manifest(named: "messenger")
    let service = WebProjectionService(
      layout: ProductLayout(canonicalRoot: FileManager.default.temporaryDirectory)
    )

    let projected = service.managementContract(for: manifest.management)
    let presentation = try XCTUnwrap(projected.presentation)
    XCTAssertEqual(
      presentation.regions.map(\.id),
      ["contacts", "threads", "conversation"]
    )
    XCTAssertEqual(
      presentation.regions.map(\.role),
      [.context, .navigation, .detail]
    )
    XCTAssertEqual(presentation.regions[2].viewID, "conversation")
    XCTAssertEqual(presentation.regions[2].actionID, "send")

    let send = try XCTUnwrap(projected.actions.first { $0.id == "send" })
    XCTAssertEqual(send.usingOperationID, FirstPartyPackageID.messengerSendOperation)
    let contactsView = try XCTUnwrap(projected.views.first { $0.id == "contacts" })
    XCTAssertEqual(
      contactsView.resultSchema,
      .array(
        .object([
          "id": .scalar(.text),
          "name": .scalar(.text),
          "kind": .scalar(.text),
        ])
      )
    )

    let encoded = try JSONEncoder().encode(projected)
    let roundTrip = try JSONDecoder().decode(
      NativeManagementContract.self,
      from: encoded
    )
    XCTAssertEqual(roundTrip, projected)

    let json = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    )
    let encodedPresentation = try XCTUnwrap(json["presentation"] as? [String: Any])
    let encodedRegions = try XCTUnwrap(
      encodedPresentation["regions"] as? [[String: Any]]
    )
    XCTAssertEqual(encodedRegions[0]["role"] as? String, "context")
    XCTAssertEqual(encodedRegions[1]["view_id"] as? String, "threads")
    XCTAssertEqual(encodedRegions[2]["action_id"] as? String, "send")
    let encodedAction = try XCTUnwrap(
      (json["actions"] as? [[String: Any]])?.first { ($0["id"] as? String) == "send" }
    )
    XCTAssertEqual(
      encodedAction["usingOperationID"] as? String,
      FirstPartyPackageID.messengerSendOperation
    )
    let encodedView = try XCTUnwrap(
      (json["views"] as? [[String: Any]])?.first { ($0["id"] as? String) == "contacts" }
    )
    XCTAssertNotNil(encodedView["resultSchema"] as? [String: Any])
  }

  func testManagementProjectionKeepsOptionalContractMetadataBackwardCompatibleAndBounded() throws {
    let legacyAction = Data(
      #"{"id":"run","summary":"","parameters":[],"inputTypes":{},"inputDefaults":{},"inputChoices":{},"mutating":false,"requiredCapabilityIDs":[],"scope":"inventory","result":{}}"#
        .utf8
    )
    let decodedAction = try JSONDecoder().decode(
      NativeManagementAction.self,
      from: legacyAction
    )
    XCTAssertNil(decodedAction.usingOperationID)

    let legacyView = Data(
      #"{"id":"status","summary":"","source":"state","scope":"inventory","result":{}}"#.utf8
    )
    let decodedView = try JSONDecoder().decode(NativeManagementView.self, from: legacyView)
    XCTAssertNil(decodedView.resultSchema)

    let tooManyFields = Dictionary(
      uniqueKeysWithValues: (0...32).map {
        ("field-\($0)", ManagementValueSchema.scalar(.text))
      }
    )
    let oversized = try ManagementView(
      id: "oversized",
      resultSchema: .object(tooManyFields)
    )
    let service = WebProjectionService(
      layout: ProductLayout(canonicalRoot: FileManager.default.temporaryDirectory)
    )
    let interface = try ObjectManagementInterface(views: [oversized])
    let projected = service.managementContract(
      for: interface
    )
    XCTAssertNil(projected.views.first?.resultSchema)
  }

  func testManagementPresentationProjectionRejectsUnboundedOrInvalidRegions() throws {
    let tooMany = try (0..<9).map { index in
      try NativeManagementRegion(
        id: "region-" + String(index),
        role: .context,
        viewID: "view-" + String(index)
      )
    }
    XCTAssertThrowsError(try NativeManagementPresentation(regions: tooMany))

    let duplicateRoles = [
      try NativeManagementRegion(id: "first", role: .context, viewID: "one"),
      try NativeManagementRegion(id: "second", role: .context, viewID: "two"),
    ]
    XCTAssertThrowsError(try NativeManagementPresentation(regions: duplicateRoles))

    let noBinding = Data(
      #"{"regions":[{"id":"unbound","role":"detail"}]}"#.utf8
    )
    XCTAssertThrowsError(
      try JSONDecoder().decode(NativeManagementPresentation.self, from: noBinding)
    )

    let unknownKey = Data(
      #"{"regions":[],"unexpected":"must-not-cross-boundary"}"#.utf8
    )
    XCTAssertThrowsError(
      try JSONDecoder().decode(NativeManagementPresentation.self, from: unknownKey)
    )
  }

  func testManagementProjectionRedactsOnlySecretContents() throws {
    let secret = try ManagementField(
      id: "api-key",
      label: "API key",
      kind: .secret
    )
    let path = try ManagementField(
      id: "working-directory",
      label: "Working directory",
      kind: .path
    )
    let interface = try ObjectManagementInterface(fields: [secret, path])
    let service = WebProjectionService(
      layout: ProductLayout(canonicalRoot: FileManager.default.temporaryDirectory)
    )
    let fields = service.managementContract(
      for: interface,
      configuration: [
        "api-key": .string("raw-secret"),
        "working-directory": .string("/private/workspace"),
      ],
      credentialHandles: [secret.id: "credential-handle"]
    ).fields

    let projectedSecret = try XCTUnwrap(fields.first { $0.id == "api-key" })
    XCTAssertNil(projectedSecret.currentValue)
    XCTAssertNil(projectedSecret.effectiveValue)
    XCTAssertEqual(projectedSecret.valueSource, "redacted")

    let projectedPath = try XCTUnwrap(fields.first { $0.id == "working-directory" })
    XCTAssertEqual(projectedPath.currentValue, .string("/private/workspace"))
    XCTAssertEqual(projectedPath.effectiveValue, .string("/private/workspace"))
    XCTAssertEqual(projectedPath.valueSource, "stored")
  }

  func testManagementProjectionExposesSafeSecretOriginWithoutHandle() throws {
    let secret = try ManagementField(
      id: "api-key",
      label: "API key",
      kind: .secret
    )
    let interface = try ObjectManagementInterface(fields: [secret])
    let service = WebProjectionService(
      layout: ProductLayout(canonicalRoot: FileManager.default.temporaryDirectory)
    )

    let inherited = try XCTUnwrap(
      service.managementContract(
        for: interface,
        credentialHandles: [secret.id: "opaque-handle"],
        credentialSources: ["api-key": "general"]
      ).fields.first
    )
    XCTAssertNil(inherited.currentValue)
    XCTAssertNil(inherited.effectiveValue)
    XCTAssertEqual(inherited.valueSource, "inherited_from_general")
    XCTAssertEqual(inherited.credentialSource, "general")

    let local = try XCTUnwrap(
      service.managementContract(
        for: interface,
        credentialHandles: [secret.id: "opaque-handle"],
        credentialSources: ["api-key": "local"]
      ).fields.first
    )
    XCTAssertEqual(local.valueSource, "redacted")
    XCTAssertEqual(local.credentialSource, "local")

    let cleared = try XCTUnwrap(
      service.managementContract(
        for: interface,
        credentialSources: ["api-key": "cleared"]
      ).fields.first
    )
    XCTAssertNil(cleared.currentValue)
    XCTAssertNil(cleared.effectiveValue)
    XCTAssertEqual(cleared.valueSource, "absent")
    XCTAssertEqual(cleared.credentialSource, "cleared")

    let encoded = String(
      decoding: try JSONEncoder().encode(inherited),
      as: UTF8.self
    )
    XCTAssertTrue(encoded.contains("\"credentialSource\":\"general\""))
    XCTAssertFalse(encoded.contains("opaque-handle"))
  }

  func testCLIInventoryCurrentValueTracksInheritedLocalClearedAndLegacySecrets() throws {
    let root = temporaryRoot("cli-secret-current")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    try MikroKhorosPathContext.$canonicalRootOverride.withValue(root) {
      let secretField = try ManagementField(
        id: "api-key",
        label: "API key",
        kind: .secret,
        required: true
      )
      let manifest = try ObjectPackageManifest(
        id: "example.cli-secret-current",
        version: "1.0.0",
        displayName: "CLI secret current",
        installation: PackageInstallationPolicy(onInstall: .createInventoryObject),
        object: DeclarativeObjectDefinition(
          type: "cli-secret-current.object",
          name: "CLI secret current"
        ),
        management: ObjectManagementInterface(fields: [secretField])
      )
      let inventory = try InventoryStore(
        limits: .defaults,
        runtimeRegistry: .installedCLI()
      )
      let installed = try inventory.install(data: JSONEncoder().encode(manifest))
      let general = try XCTUnwrap(installed.inventoryObject)
      _ = try inventory.setSecret(
        id: general.id,
        fieldID: secretField.id,
        value: Data("general-secret".utf8)
      )

      let worldID = String(repeating: "a", count: 32)
      let fork = try inventory.fork(id: general.id, worldID: worldID)
      let forkCurrent = try InteractiveConsole.inventoryConfigurationCurrentValue(
        inventoryID: fork.id,
        field: secretField,
        configuration: .defaults
      )
      XCTAssertEqual(forkCurrent?.source, .inheritedFromGeneral)
      XCTAssertTrue(forkCurrent?.isSecret == true)
      XCTAssertEqual(forkCurrent?.promptValue, "set")
      XCTAssertTrue(forkCurrent?.generalValueIsSecret == true)
      XCTAssertNil(forkCurrent?.value)

      _ = try inventory.setSecret(
        id: fork.id,
        fieldID: secretField.id,
        value: Data("local-secret".utf8)
      )
      let localCurrent = try InteractiveConsole.inventoryConfigurationCurrentValue(
        inventoryID: fork.id,
        field: secretField,
        configuration: .defaults
      )
      XCTAssertEqual(localCurrent?.source, .redacted)
      XCTAssertTrue(localCurrent?.isSecret == true)
      XCTAssertEqual(localCurrent?.promptValue, "set")
      XCTAssertTrue(localCurrent?.generalValueIsSecret == true)
      XCTAssertNil(localCurrent?.value)

      _ = try inventory.clearSecret(id: fork.id, fieldID: secretField.id)
      let clearedCurrent = try InteractiveConsole.inventoryConfigurationCurrentValue(
        inventoryID: fork.id,
        field: secretField,
        configuration: .defaults
      )
      XCTAssertEqual(clearedCurrent?.source, .absent)
      XCTAssertFalse(clearedCurrent?.isSecret == true)
      XCTAssertTrue(clearedCurrent?.hasGeneralValue == true)
      XCTAssertNil(clearedCurrent?.promptValue)

      // A record decoded from the pre-inheritance format has no mode map.
      // The parent's secret must not appear as the fork's current value; the
      // explicit Use from General action remains a deliberate opt-in.
      let legacy = InventoryObjectRecord(
        name: "Legacy isolated fork",
        packageID: general.packageID,
        packageVersion: general.packageVersion,
        packageHash: general.packageHash,
        configuration: general.configuration,
        requestedCapabilities: general.requestedCapabilities,
        grantedCapabilities: general.grantedCapabilities,
        managementState: general.managementState,
        forkProvenance: InventoryForkProvenance(
          parentInventoryObjectID: general.id,
          parentRevision: general.revision
        ),
        worldBinding: InventoryWorldBinding(worldID: worldID),
        configurationOverrides: general.configuration
      )
      var legacyDocument = inventory.document
      legacyDocument.objects.append(legacy)
      let legacyEncoder = JSONEncoder()
      legacyEncoder.dateEncodingStrategy = .iso8601
      try legacyEncoder.encode(legacyDocument).write(to: inventory.url, options: .atomic)
      let legacyCurrent = try InteractiveConsole.inventoryConfigurationCurrentValue(
        inventoryID: legacy.id,
        field: secretField,
        configuration: .defaults
      )
      XCTAssertEqual(legacyCurrent?.source, .absent)
      XCTAssertFalse(legacyCurrent?.isSecret == true)
      XCTAssertNil(legacyCurrent?.value)
      XCTAssertNil(legacyCurrent?.promptValue)
    }
  }

  func testManagementProjectionPreservesRepeatedCurrentValues() throws {
    let field = try ManagementField(
      id: "allowed-models",
      label: "Allowed models",
      kind: .text,
      control: .list,
      valueShape: .repeated
    )
    let interface = try ObjectManagementInterface(fields: [field])
    let projected = try XCTUnwrap(
      WebProjectionService(
        layout: ProductLayout(canonicalRoot: FileManager.default.temporaryDirectory)
      ).managementContract(
        for: interface,
        configuration: [
          "allowed-models": .array([.string("gpt-test"), .string("gpt-prod")])
        ]
      ).fields.first
    )
    XCTAssertEqual(
      projected.currentValue,
      .array([.string("gpt-test"), .string("gpt-prod")])
    )
    XCTAssertEqual(projected.effectiveValue, projected.currentValue)
    XCTAssertEqual(projected.control, "list")
  }

  func testCapabilityDescriptorDeclaresTextControlsWithoutLabelHeuristics() throws {
    let profile = try XCTUnwrap(
      CommandCatalog.all.first(where: { $0.kind == .agentProfileSet })
    )
    let profileDescriptor = CLIWebCapabilityRegistry.descriptor(for: profile)
    XCTAssertFalse(
      profileDescriptor.fields.contains { ["credential-env", "working-directory"].contains($0.id) })
    let profileName = try XCTUnwrap(profileDescriptor.fields.first { $0.id == "name" })
    let endpoint = try XCTUnwrap(profileDescriptor.fields.first { $0.id == "endpoint" })
    XCTAssertEqual(profileName.kind, "text")
    XCTAssertEqual(profileName.control, "textField")
    XCTAssertEqual(endpoint.kind, "text")
    XCTAssertEqual(endpoint.control, "textField")

    let configure = try XCTUnwrap(
      CommandCatalog.all.first(where: { $0.kind == .agentConfigure })
    )
    let configureDescriptor = CLIWebCapabilityRegistry.descriptor(for: configure)
    let maximum = try XCTUnwrap(configureDescriptor.fields.first { $0.id == "max-actions" })
    XCTAssertEqual(maximum.kind, "integer")
    XCTAssertEqual(maximum.control, "numberField")
  }

  func testCapabilityFieldRoundTripsCurrentAndEffectiveValuesSeparately() throws {
    let field = WebCapabilityField(
      id: "maximum-actions",
      label: "Maximum actions",
      syntax: .option("--max-actions"),
      cardinality: .required,
      safeDefault: "4",
      kind: "integer",
      currentValue: "8",
      effectiveValue: "8",
      valueSource: "stored"
    )
    let data = try JSONEncoder().encode(field)
    let decoded = try JSONDecoder().decode(WebCapabilityField.self, from: data)
    XCTAssertEqual(decoded.safeDefault, "4")
    XCTAssertEqual(decoded.currentValue, "8")
    XCTAssertEqual(decoded.effectiveValue, "8")
    XCTAssertEqual(decoded.valueSource, "stored")
    XCTAssertEqual(decoded.kind, "integer")
  }

  func testCapabilityFieldHistoryOmitDoesNotHideNonSecretCurrentValue() throws {
    let field = WebCapabilityField(
      id: "endpoint",
      label: "Provider endpoint",
      syntax: .option("--endpoint"),
      cardinality: .optional,
      safeDefault: "https://api.example.com",
      historyPolicy: .omit,
      kind: "text",
      currentValue: "https://example.com/v1/responses",
      effectiveValue: "https://example.com/v1/responses",
      valueSource: "stored"
    )
    XCTAssertEqual(field.currentValue, "https://example.com/v1/responses")
    XCTAssertEqual(field.effectiveValue, "https://example.com/v1/responses")
    XCTAssertEqual(field.valueSource, "stored")
    XCTAssertEqual(field.safeDefault, "https://api.example.com")
  }

  func testCapabilityFieldRedactsTypedSecretEvenWhenCallerProvidesValue() throws {
    let field = WebCapabilityField(
      id: "credential",
      label: "Credential",
      syntax: .option("--credential"),
      cardinality: .optional,
      kind: "secret",
      currentValue: "must-not-cross-boundary",
      effectiveValue: "must-not-cross-boundary"
    )
    XCTAssertNil(field.currentValue)
    XCTAssertNil(field.effectiveValue)
    XCTAssertEqual(field.valueSource, "redacted")
    XCTAssertTrue(field.isSecret)
  }

  func testAgentProjectionCarriesSafePersistedProfileValuesForReopening() throws {
    let root = temporaryRoot("web-profile-current")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try AgentStore(
      url: root.appendingPathComponent("agents.json"),
      maximumBytes: RuntimeLimits.defaults.maximumAgentStoreBytes
    )
    let agent = try store.create(name: "Profile agent", maximumActionsPerResponse: 8)
    let profile = try AIProfile(
      name: "Saved profile",
      adapterID: "openai",
      transport: .openAIResponses,
      model: "gpt-test",
      endpoint: "https://example.com/v1/responses",
      credentialEnvironmentVariable: "OPENAI_API_KEY",
      temperature: 0.4,
      maximumOutputTokens: 128,
      reasoningEffort: "medium",
      workingDirectory: nil
    )
    _ = try store.setProfile(profile, for: agent.id)
    try store.save()

    let row = try XCTUnwrap(
      WebProjectionService(layout: ProductLayout(canonicalRoot: root))
        .agents()
        .agents
        .first
    )
    XCTAssertEqual(row.maximumActionsPerResponse, 8)
    XCTAssertNil(row.profileValues)
    let projections = WebProjectionService(layout: ProductLayout(canonicalRoot: root))
    let editor = try XCTUnwrap(projections.profileEditor(agentID: agent.id))
    XCTAssertEqual(editor.agentID, agent.id)
    XCTAssertEqual(editor.profileValues?["name"], "Saved profile")
    XCTAssertEqual(editor.profileValues?["adapter"], "openai")
    XCTAssertEqual(editor.profileValues?["model"], "gpt-test")
    XCTAssertEqual(editor.profileValues?["endpoint"], "https://example.com/v1/responses")
    XCTAssertEqual(editor.profileValues?["max-output-tokens"], "128")
    XCTAssertNil(editor.profileValues?["credential-env"])

    let localAgent = try store.create(name: "Local profile agent", maximumActionsPerResponse: 8)
    let localProfile = try AIProfile(
      name: "Saved local profile",
      adapterID: "codex",
      transport: .localCLI,
      model: "default",
      workingDirectory: root.path
    )
    _ = try store.setProfile(localProfile, for: localAgent.id)
    try store.save()
    let localRow = try XCTUnwrap(
      WebProjectionService(layout: ProductLayout(canonicalRoot: root))
        .agents()
        .agents
        .first { $0.id == localAgent.id }
    )
    XCTAssertNil(localRow.profileValues)
    let localEditor = try XCTUnwrap(projections.profileEditor(agentID: localAgent.id))
    XCTAssertNil(localEditor.profileValues?["working-directory"])
    XCTAssertNil(localEditor.profileValues?["endpoint"])
    XCTAssertNil(try projections.profileEditor(agentID: String(repeating: "0", count: 32)))
  }

  func testCanonicalInventoryAndTemplateWiresDoNotReintroducePackageColumns() throws {
    let management = NativeManagementContract(fields: [], actions: [], views: [], notifications: [])
    let readiness = NativeInventoryReadiness(
      isReady: true,
      missingConfigurationFieldIDs: [],
      missingCredentialFieldIDs: [],
      missingCapabilityIDs: []
    )
    let source = NativeInventorySourceRow(
      id: String(repeating: "a", count: 32),
      name: "Object source",
      folderID: String(repeating: "b", count: 32),
      packageID: "legacy.package",
      packageVersion: "9.9.9",
      packageHash: String(repeating: "c", count: 64),
      revision: 3,
      configurationFieldIDs: [],
      credentialFieldIDs: [],
      requestedCapabilityIDs: [],
      grantedCapabilityIDs: [],
      readiness: readiness,
      management: management,
      visual: WorldVisualIdentitySnapshot(shapeIndex: 0, colorIndex: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
    let component = NativeTemplateComponentRow(
      key: "object",
      packageID: "legacy.package",
      packageVersion: "9.9.9",
      inventoryName: "Object source",
      requestedCoordinate: WorldCoordinateSnapshot(x: 0, y: 0),
      ownedObjectKeys: []
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let sourceJSON = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: encoder.encode(source)) as? [String: Any]
    )
    let componentJSON = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: encoder.encode(component)) as? [String: Any]
    )
    XCTAssertNil(sourceJSON["packageID"])
    XCTAssertNil(sourceJSON["packageVersion"])
    XCTAssertNil(sourceJSON["packageHash"])
    XCTAssertNil(sourceJSON["folderID"])
    XCTAssertNil(componentJSON["packageID"])
    XCTAssertNil(componentJSON["packageVersion"])
    XCTAssertEqual(sourceJSON["name"] as? String, "Object source")
    XCTAssertEqual(componentJSON["inventoryName"] as? String, "Object source")

    let snapshot = NativeInventorySnapshot(
      folders: [],
      sources: [source],
      worlds: [],
      counts: NativeInventoryCounts(folders: 3, sources: 1, readySources: 1)
    )
    let snapshotJSON = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: encoder.encode(snapshot)) as? [String: Any]
    )
    XCTAssertNil(snapshotJSON["folders"])
    let countsJSON = try XCTUnwrap(snapshotJSON["counts"] as? [String: Any])
    XCTAssertNil(countsJSON["folders"])
  }

  func testWebResetCancelClearsTheHostChallenge() throws {
    let root = temporaryRoot("web-reset-cancel")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let reset = try ProductDataResetService(
      root: root,
      identityProvider: { String(repeating: "d", count: 32) }
    )
    let router = KhorosWebRouter(
      projection: WorldProjectionService(layout: ProductLayout(canonicalRoot: root)),
      productDataReset: reset
    )
    router.setEndpoint(port: 43199)
    let headers = [
      "host": ["127.0.0.1:43199"],
      "origin": ["http://127.0.0.1:43199"],
      "content-type": ["application/json"],
    ]
    let first = router.route(
      KhorosWebRequest(
        method: "POST",
        uri: "/api/v1/settings/data-reset",
        headers: headers,
        body: Data(#"{"action":"confirm_first"}"#.utf8)
      )
    )
    XCTAssertEqual(first.statusCode, 200)
    let firstJSON = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: first.body) as? [String: Any]
    )
    let token = try XCTUnwrap(firstJSON["token"] as? String)
    guard case .waitingForSecondConfirmation = reset.confirmationState else {
      return XCTFail("first confirmation did not create a challenge")
    }

    let cancel = router.route(
      KhorosWebRequest(
        method: "POST",
        uri: "/api/v1/settings/data-reset",
        headers: headers,
        body: Data(#"{"action":"cancel","token":"\#(token)"}"#.utf8)
      )
    )
    XCTAssertEqual(cancel.statusCode, 200)
    let cancelJSON = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: cancel.body) as? [String: Any]
    )
    XCTAssertEqual(cancelJSON["state"] as? String, "awaiting_first_confirmation")
    guard case .awaitingFirstConfirmation = reset.confirmationState else {
      return XCTFail("cancel left a reset challenge staged")
    }
  }

  func testInventorySurfaceUsesGroupSidebarAndObjectGrid() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: asset.data, encoding: .utf8))
    XCTAssertTrue(script.contains("inventory-group-list"))
    XCTAssertTrue(script.contains("General sources"))
    XCTAssertTrue(
      script.contains("Install an object from General, or install a World-specific duplicate."))
    XCTAssertTrue(script.contains("Install in World"))
    XCTAssertTrue(script.contains("if (sourceGroupID === \"general\")"))
    XCTAssertTrue(script.contains("Duplicate origin"))
    XCTAssertTrue(script.contains("General with local changes"))
    XCTAssertTrue(script.contains("source?.origin === \"forked_from_general\""))
    XCTAssertTrue(script.contains("canUseGeneral"))
    XCTAssertTrue(script.contains("credentialSource"))
    XCTAssertTrue(script.contains("Cleared here"))
    XCTAssertFalse(script.contains("nativeActionButton(\"New folder\""))
    XCTAssertFalse(script.contains("nativeActionButton(\"Deploy…\""))
    XCTAssertFalse(script.contains("function renderPackages"))
  }

  func testWorldInspectorUsesOverviewAndGenericUsingPresentation() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: asset.data, encoding: .utf8))
    let markupAsset = try XCTUnwrap(WebAssetStore().asset(for: "/"))
    let markup = try XCTUnwrap(String(data: markupAsset.data, encoding: .utf8))
    let stylesAsset = try XCTUnwrap(WebAssetStore().asset(for: "/styles.css"))
    let styles = try XCTUnwrap(String(data: stylesAsset.data, encoding: .utf8))

    XCTAssertTrue(script.contains("{ id: \"overview\", label: \"Overview\""))
    XCTAssertTrue(script.contains("id: \"using\""))
    XCTAssertTrue(markup.contains("class=\"inspector-tabs\""))
    XCTAssertTrue(markup.contains("aria-orientation=\"horizontal\""))
    XCTAssertFalse(markup.contains("class=\"inspector-layout\""))
    XCTAssertFalse(markup.contains("class=\"inspector-nav\""))
    XCTAssertTrue(styles.contains("grid-template-rows: auto auto minmax(0, 1fr)"))
    XCTAssertTrue(
      styles.contains(
        "grid-template-columns: minmax(0, 1fr) auto minmax(0, 1fr)"
      )
    )
    XCTAssertTrue(styles.contains(".inspector-tabs"))
    XCTAssertTrue(
      script.contains(
        "elements.inspectorIdentity.hidden = section.id !== \"overview\""
      )
    )
    XCTAssertTrue(script.contains("if (event.key === \"ArrowRight\")"))
    XCTAssertTrue(script.contains("if (event.key === \"ArrowLeft\")"))
    XCTAssertTrue(script.contains("strictWebManagementPresentation"))
    XCTAssertTrue(script.contains("populateManagementPresentation"))
    XCTAssertTrue(script.contains("presentationResolvedValues"))
    XCTAssertTrue(script.contains("function presentationRegionLabel(region)"))
    XCTAssertTrue(script.contains("return formatKey(region?.id || \"region\")"))
    XCTAssertFalse(script.contains("return \"Contacts\""))
    XCTAssertTrue(
      script.contains("function presentationItems(payload, region, declaredView = null)")
    )
    XCTAssertTrue(script.contains("Array.isArray(payload[region.id])"))
    XCTAssertTrue(script.contains("const result = declaredView?.result"))
    XCTAssertTrue(
      script.contains(
        "const matchingKeys = resultKeys.filter((key) => "
          + "Array.isArray(payload[key]))"
      )
    )
    XCTAssertTrue(script.contains("if (matchingKeys.length !== 1) return []"))
    XCTAssertTrue(script.contains("payload[matchingKeys[0]].slice(0, 256)"))
    XCTAssertTrue(script.contains("presentationItems(payload, region, declaredView)"))
    XCTAssertFalse(script.contains("Object.values(payload).find(Array.isArray)"))
    XCTAssertTrue(script.contains("function presentationActionIsReady(regions, index)"))
    XCTAssertTrue(script.contains("function presentationRegionUsesSelector(region)"))
    XCTAssertTrue(script.contains("function appendPresentationSelector(card"))
    XCTAssertTrue(
      script.contains(
        "item.summary || item.preview || item.description || item.sender"
      )
    )
    XCTAssertTrue(script.contains("typeof item?.read === \"boolean\""))
    XCTAssertTrue(script.contains("item.read ? \"Read\" : \"Delivered\""))
    XCTAssertTrue(script.contains("object-workspace-item-status"))
    XCTAssertTrue(script.contains("name: `presentation-${region.id}`"))
    XCTAssertTrue(script.contains("preserveCurrentLabel: false"))
    XCTAssertTrue(script.contains("selector.input.dataset.presentationSelector"))
    XCTAssertTrue(
      script.contains(
        "const selectorStack = node(\"div\", \"object-workspace-selector-stack\")"
      )
    )
    XCTAssertTrue(
      script.contains("const mainSurface = node(\"div\", \"object-workspace-main\")")
    )
    XCTAssertTrue(script.contains("object-workspace-vertical"))
    XCTAssertTrue(script.contains("object-workspace-action-trigger"))
    XCTAssertTrue(script.contains("objectSubtitle(object)"))
    XCTAssertTrue(script.contains("icon(index === 0 ? \"info\" : \"cube\")"))
    XCTAssertTrue(
      script.contains("return { root, input, control: input }"),
      "dynamic ObjectSDK fields must satisfy the shared management-control contract"
    )
    XCTAssertTrue(script.contains("itemNode.disabled = true"))
    XCTAssertTrue(script.contains("item.disabled = false"))
    XCTAssertTrue(script.contains("region.view_id"))
    XCTAssertTrue(script.contains("region.action_id"))
    XCTAssertFalse(script.contains("MessengerLayout"))
    XCTAssertFalse(script.contains("MarketplaceForm"))
    XCTAssertTrue(markup.contains("id=\"webOverlayPortal\""))
    XCTAssertTrue(styles.contains(".web-overlay-portal"))
    XCTAssertTrue(script.contains("event.key === \"Escape\" && state.webCombobox"))
    XCTAssertTrue(script.contains("event.key === \"Escape\" && state.webAutocomplete"))
    XCTAssertTrue(script.contains("closeWebCombobox({ restoreFocus: true })"))
    XCTAssertTrue(script.contains("closeWebAutocomplete({ restoreFocus: true })"))
    XCTAssertTrue(styles.contains("grid-template-columns: minmax(168px, 0.72fr)"))
    XCTAssertTrue(styles.contains(".workspace-region-detail .object-workspace-items"))
    XCTAssertTrue(styles.contains(".object-workspace-grid.object-workspace-vertical"))
    XCTAssertTrue(styles.contains(".object-workspace-vertical .object-workspace-selector-stack"))
    XCTAssertTrue(styles.contains(".object-workspace-vertical .object-workspace-main"))
    XCTAssertTrue(styles.contains("grid-template-columns: repeat(3, minmax(0, 1fr))"))
    XCTAssertTrue(styles.contains(".object-workspace-selector-action.is-expanded"))
    XCTAssertTrue(script.contains("selectorHost: selectorRegion ? selectorStack : null"))
    XCTAssertTrue(styles.contains("flex: 1 1 48px"))
    XCTAssertTrue(styles.contains("min-height: 48px"))
    XCTAssertTrue(styles.contains(".object-workspace-composer .web-textarea"))
    XCTAssertTrue(styles.contains("min-height: 64px"))
    XCTAssertTrue(styles.contains(".object-workspace-composer .inline-status"))
    XCTAssertTrue(styles.contains(".workspace-message"))
    XCTAssertTrue(styles.contains("message-detail message-time message-status"))
  }

  func testWorldSidebarInventoryOpensTheConcreteObjectIndexWithoutDuplicateEntry() throws {
    let markupAsset = try XCTUnwrap(WebAssetStore().asset(for: "/"))
    let markup = try XCTUnwrap(String(data: markupAsset.data, encoding: .utf8))
    let scriptAsset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: scriptAsset.data, encoding: .utf8))

    XCTAssertTrue(markup.contains("id=\"inventoryShortcut\""))
    XCTAssertFalse(markup.contains("id=\"worldObjectIndexButton\""))
    XCTAssertTrue(markup.contains(">All world objects<"))
    XCTAssertTrue(markup.contains("id=\"spaceObjects\""))
    XCTAssertTrue(script.contains("option.dataset.appView = view"))
    XCTAssertTrue(script.contains("link.dataset.view = view"))
    XCTAssertTrue(script.contains("function renderWorldInventoryShortcut(snapshot)"))
    XCTAssertTrue(script.contains("void openWorldObjectIndex(elements.inventoryShortcut)"))
    XCTAssertTrue(script.contains("resetDialogFrame(\n    \"All world objects\""))
    XCTAssertTrue(script.contains("void openObject(object.id, row)"))
    XCTAssertFalse(
      script.contains("switchWebView(\"inventory\");\n  });\n  elements.settingsButton")
    )
  }

  func testWorldCellMenusUseDedicatedTransactionalAddDeleteFlow() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: asset.data, encoding: .utf8))

    XCTAssertTrue(script.contains("/api/v1/world/cell"))
    XCTAssertTrue(script.contains("requestWorldCellMutation(\"source_options\""))
    XCTAssertTrue(script.contains("requestWorldCellMutation(\"add\""))
    XCTAssertTrue(script.contains("requestWorldCellMutation(\"delete_preview\""))
    XCTAssertTrue(script.contains("requestWorldCellMutation(\"begin\""))
    XCTAssertTrue(script.contains("requestWorldCellMutation(\"confirm_first\""))
    XCTAssertTrue(script.contains("requestWorldCellMutation(\"confirm_second\""))
    XCTAssertTrue(script.contains("This General source will be added to this World"))
    XCTAssertTrue(script.contains("Final confirmation unlocks in"))
    XCTAssertTrue(script.contains("cancelWorldCellMutationChallenge"))
    XCTAssertTrue(script.contains("Add object…"))
  }

  func testWorldObjectIndexUsesBoundedPagingAndKeepsDeletedPinsAvailableToUnpin() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: asset.data, encoding: .utf8))

    XCTAssertTrue(script.contains("/api/v1/world-objects"))
    XCTAssertTrue(script.contains("concreteObjectCount"))
    XCTAssertTrue(script.contains("Load more objects"))
    XCTAssertTrue(script.contains("Unavailable pinned object. Unpin."))
    XCTAssertTrue(script.contains("Keep current value ("))
    XCTAssertTrue(script.contains("managementDirty"))
  }

  func testGenericWebPayloadPreservesFalseAndExplicitEmptyRepeatedValues() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: asset.data, encoding: .utf8))

    XCTAssertTrue(script.contains("control.dataset.webFieldDirty = \"false\""))
    XCTAssertTrue(script.contains("const dirty = control.dataset.webFieldDirty === \"true\""))
    XCTAssertTrue(script.contains("values = [control.checked ? \"true\" : \"false\"]"))
    XCTAssertTrue(script.contains("if (!values.length && (dirty || hasInitialValue)) values = []"))
    XCTAssertTrue(
      script.contains("if (values.length || dirty || hasInitialValue) fields[field.id] = values"))
  }

  func testInventorySourceCompositionKeepsOwnedChildrenInsideTheSourceCard() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let script = try XCTUnwrap(String(data: asset.data, encoding: .utf8))

    let catalog = try XCTUnwrap(WebAssetStore().asset(for: "/catalog.js"))
    XCTAssertTrue(
      String(decoding: catalog.data, as: UTF8.self).contains("validInventoryComposition"))
    XCTAssertTrue(script.contains("Definition composition"))
    XCTAssertTrue(
      script.contains(
        "Owned child objects remain part of this source and are not separate Inventory cards.")
    )
    XCTAssertTrue(script.contains("parentNodeKey"))
    XCTAssertTrue(script.contains("kind === \"owned\""))
  }
}
