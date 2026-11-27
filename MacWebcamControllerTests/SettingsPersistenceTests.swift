import XCTest
@testable import MacWebcamController

final class SettingsPersistenceTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var persistence: SettingsPersistence!

    override func setUp() {
        super.setUp()
        suiteName = "SettingsPersistenceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        persistence = SettingsPersistence(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        persistence = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testPortableFileOmitsLocalIdentityAndThumbnail() throws {
        var source = CameraPreset(name: "Desk", values: ["hue": -10, "exposureAbsolute": 30_000],
                                  focusAutoEnabled: false, exposureMode: 1, starter: .backlit)
        source.thumbnailData = Data([1, 2, 3])
        let data = try PresetFile(source).encoded()
        let imported = try PresetFile.decode(data)
        XCTAssertEqual(imported.name, source.name)
        XCTAssertEqual(imported.values, source.values)
        XCTAssertEqual(imported.focusAutoEnabled, false)
        XCTAssertEqual(imported.exposureMode, 1)
        XCTAssertNotEqual(imported.id, source.id)
        XCTAssertNil(imported.thumbnailData)
        XCTAssertNil(imported.starter)
    }

    func testPortableFileRejectsUnsupportedSchemaAndInvalidValues() throws {
        for json in [
            #"{"version":2,"name":"Desk","values":{"brightness":10}}"#,
            #"{"version":1,"name":"Desk","values":{"brightness":65535}}"#,
            #"{"version":1,"name":"Desk","values":{"focusAbsolute":-1}}"#,
            #"{"version":1,"name":"Desk","values":{"other":1}}"#,
            #"{"version":1,"name":"Desk","values":{},"exposureMode":3}"#,
            #"{"version":1,"name":"Desk","values":{}}"#
        ] {
            XCTAssertThrowsError(try PresetFile.decode(Data(json.utf8)), json)
        }
    }

    func testPresetNameCollisionsDoNotOverwriteExistingEntries() {
        XCTAssertEqual(CameraPreset.unusedName("Desk", existing: ["desk", "Desk 2"]), "Desk 3")
        XCTAssertEqual(CameraPreset.unusedName("Desk", existing: ["Daylight"]), "Desk")
    }

    func testSavesLoadsAndClearsControlValuesPerCamera() {
        persistence.save(value: -12, for: .brightness, cameraID: "camera-a")

        XCTAssertEqual(persistence.load(for: .brightness, cameraID: "camera-a"), -12)
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "camera-b"))

        persistence.clearAll(cameraID: "camera-a")
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "camera-a"))
    }

    func testMigratesValuesAndPresetsWithoutDeletingSource() throws {
        persistence.save(value: 42, for: .contrast, cameraID: "old-port")
        persistence.savePresets([
            CameraPreset(name: "Desk", values: [UVCControl.contrast.rawValue: 42])
        ], cameraID: "old-port")

        persistence.migrateCameraData(from: "old-port", to: "new-port")

        XCTAssertEqual(persistence.load(for: .contrast, cameraID: "new-port"), 42)
        XCTAssertEqual(persistence.load(for: .contrast, cameraID: "old-port"), 42)
        let migrated = persistence.loadPresets(cameraID: "new-port")
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.first?.name, "Desk")
        XCTAssertEqual(migrated.first?.values[UVCControl.contrast.rawValue], 42)
    }

    func testManualFocusModeMigratesWithoutOverwritingDestination() {
        XCTAssertNil(persistence.loadFocusAuto(cameraID: "new-port"))
        persistence.saveFocusAuto(false, cameraID: "old-port")
        persistence.save(value: 144, for: .focusAbsolute, cameraID: "old-port")

        persistence.migrateCameraData(from: "old-port", to: "new-port")
        XCTAssertEqual(persistence.loadFocusAuto(cameraID: "new-port"), false)
        XCTAssertEqual(persistence.load(for: .focusAbsolute, cameraID: "new-port"), 144)

        persistence.saveFocusAuto(true, cameraID: "new-port")
        persistence.save(value: 168, for: .focusAbsolute, cameraID: "new-port")
        persistence.migrateCameraData(from: "old-port", to: "new-port")
        XCTAssertEqual(persistence.loadFocusAuto(cameraID: "new-port"), true)
        XCTAssertEqual(persistence.load(for: .focusAbsolute, cameraID: "new-port"), 168)
    }

    func testExposureAndWhiteBalanceModesMigrateWithoutOverwritingDestination() {
        XCTAssertNil(persistence.loadExposureMode(cameraID: "new-port"))
        XCTAssertNil(persistence.loadWhiteBalanceAuto(cameraID: "new-port"))
        persistence.saveExposureMode(1, cameraID: "old-port")
        persistence.saveWhiteBalanceAuto(false, cameraID: "old-port")

        persistence.migrateCameraData(from: "old-port", to: "new-port")
        XCTAssertEqual(persistence.loadExposureMode(cameraID: "new-port"), 1)
        XCTAssertEqual(persistence.loadWhiteBalanceAuto(cameraID: "new-port"), false)

        persistence.saveExposureMode(8, cameraID: "new-port")
        persistence.saveWhiteBalanceAuto(true, cameraID: "new-port")
        persistence.migrateCameraData(from: "old-port", to: "new-port")
        XCTAssertEqual(persistence.loadExposureMode(cameraID: "new-port"), 8)
        XCTAssertEqual(persistence.loadWhiteBalanceAuto(cameraID: "new-port"), true)
    }

    func testSavedSelectionPreservesPhysicalIdentity() {
        XCTAssertNil(persistence.loadSelection())
        let selection = CameraSelection(id: "old-port", name: "Test webcam",
            hardware: PhysicalCameraIdentity(vendorID: 1, productID: 2, interface: 1, serialNumber: "synthetic"))
        persistence.saveSelection(selection)
        XCTAssertEqual(persistence.loadSelection(), selection)
    }

    func testPresetRoundTripPreservesAllAutoModes() throws {
        let preset = CameraPreset(
            name: "Automatic",
            values: [UVCControl.brightness.rawValue: 12],
            autoExposureEnabled: true,
            whiteBalanceAutoEnabled: true,
            focusAutoEnabled: true
        )

        persistence.savePresets([preset], cameraID: "camera-a")

        let loaded = try XCTUnwrap(persistence.loadPresets(cameraID: "camera-a").first)
        XCTAssertEqual(loaded.autoExposureEnabled, true)
        XCTAssertEqual(loaded.whiteBalanceAutoEnabled, true)
        XCTAssertEqual(loaded.focusAutoEnabled, true)
    }

    func testLoadsLegacyPresetWithoutFocusAutoMode() throws {
        let id = UUID()
        let data = try JSONSerialization.data(withJSONObject: [[
            "id": id.uuidString,
            "name": "Legacy",
            "values": [UVCControl.focusAbsolute.rawValue: 25],
            "autoExposureEnabled": true,
            "whiteBalanceAutoEnabled": true
        ]])
        defaults.set(data, forKey: "presets.camera-a")

        let loaded = try XCTUnwrap(persistence.loadPresets(cameraID: "camera-a").first)
        XCTAssertEqual(loaded.id, id)
        XCTAssertNil(loaded.focusAutoEnabled)
    }

    func testLightingPresetsUseDeviceRangesAndSkipUnsupportedControls() throws {
        let wb = ControlState(minimum: 3005, maximum: 5650, resolution: 10, isSupported: true)
        let brightness = ControlState(minimum: -64, maximum: 64, resolution: 8,
                                      defaultValue: 0, hasDefault: true, isSupported: true)
        let controls: [UVCControl: ControlState] = [.whiteBalanceTemperature: wb, .brightness: brightness]

        let warm = try XCTUnwrap(LightingPreset.warmIndoor.makePreset(controls: controls, hasAutoWhiteBalance: true))
        XCTAssertEqual(warm.values, ["whiteBalanceTemperature": 3205])
        XCTAssertEqual(warm.whiteBalanceAutoEnabled, false)
        XCTAssertNil(warm.focusAutoEnabled)
        let backlit = try XCTUnwrap(LightingPreset.backlit.makePreset(controls: controls, hasAutoWhiteBalance: true))
        XCTAssertEqual(backlit.values, ["brightness": 16])
        XCTAssertNil(backlit.whiteBalanceAutoEnabled)
        XCTAssertNil(LightingPreset.daylight.makePreset(controls: [:], hasAutoWhiteBalance: true))
    }

    func testLightingPresetsPreserveLegacyPresetsAndStayDeleted() {
        let existing = CameraPreset(name: "Desk", values: ["brightness": 24])
        let starter = CameraPreset(name: "Daylight", values: ["whiteBalanceTemperature": 5600], starter: .daylight)
        persistence.savePresets([existing], cameraID: "camera-a")

        XCTAssertEqual(persistence.addLightingPresets([starter], cameraID: "camera-a").map(\.id),
                       [starter.id, existing.id])
        persistence.savePresets([], cameraID: "camera-a")
        XCTAssertTrue(persistence.addLightingPresets([starter], cameraID: "camera-a").isEmpty)
        XCTAssertEqual(persistence.addLightingPresets([starter], cameraID: "camera-b").map(\.id), [starter.id])

        persistence.migrateCameraData(from: "camera-a", to: "new-port")
        XCTAssertTrue(persistence.addLightingPresets([starter], cameraID: "new-port").isEmpty)
    }

    func testPreviousSetupPreservesExactModeAndStaysWithCamera() {
        let previous = CameraPreset(name: "Previous setup", values: ["focusAbsolute": 141], exposureMode: 2)
        persistence.savePreviousSetup(previous, cameraID: "camera-a")
        XCTAssertNil(persistence.loadPreviousSetup(cameraID: "camera-b"))

        persistence.migrateCameraData(from: "camera-a", to: "new-port")
        XCTAssertEqual(persistence.loadPreviousSetup(cameraID: "new-port")?.values, previous.values)
        XCTAssertEqual(persistence.loadPreviousSetup(cameraID: "new-port")?.exposureMode, 2)
        persistence.savePreviousSetup(nil, cameraID: "new-port")
        XCTAssertNil(persistence.loadPreviousSetup(cameraID: "new-port"))
        XCTAssertEqual(persistence.loadPreviousSetup(cameraID: "camera-a")?.id, previous.id)
    }

    func testAutomaticModesIdentifyOnlyTheirManualControls() {
        XCTAssertTrue(UVCControl.exposureAbsolute.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: false, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.gain.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: false, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.backlightCompensation.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: false, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.whiteBalanceTemperature.isManagedAutomatically(
            autoExposure: false, autoWhiteBalance: true, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.focusAbsolute.isManagedAutomatically(
            autoExposure: false, autoWhiteBalance: false, autoFocus: true
        ))
        XCTAssertFalse(UVCControl.brightness.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: true, autoFocus: true
        ))
    }
}
