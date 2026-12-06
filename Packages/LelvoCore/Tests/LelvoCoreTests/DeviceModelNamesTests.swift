import Testing
@testable import LelvoCore

struct DeviceModelNamesTests {
    @Test func mapsAllAppleDevicesToCleanFamilyNames() {
        #expect(DeviceModelNames.displayName(for: "iPhone17,1", fallback: "iPhone") == "iPhone")
        #expect(DeviceModelNames.displayName(for: "iPhone18,1", fallback: "iPhone") == "iPhone")
        #expect(DeviceModelNames.displayName(for: "iPhone18,3", fallback: "iPhone") == "iPhone")
        #expect(DeviceModelNames.displayName(for: "iPad16,3", fallback: "iPad") == "iPad")
        #expect(DeviceModelNames.displayName(for: "Mac15,12", fallback: "Mac") == "Mac")
        #expect(DeviceModelNames.displayName(for: "MacBookPro18,3", fallback: "Mac") == "Mac")
        #expect(DeviceModelNames.displayName(for: "iMac21,1", fallback: "Mac") == "Mac")
        #expect(DeviceModelNames.displayName(for: "arm64", fallback: "iPhone") == "iPhone")
        #expect(DeviceModelNames.displayName(for: "", fallback: "Mac") == "Mac")
    }
}
