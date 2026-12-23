import Flutter
import UIKit
import XCTest

class RunnerTests: XCTestCase {

  func testPhoneAndTabletOrientationPolicy() throws {
    let infoPlistURL = Bundle.main.bundleURL.appendingPathComponent("Info.plist")
    let infoPlistData = try Data(contentsOf: infoPlistURL)
    let info = try PropertyListSerialization.propertyList(
      from: infoPlistData,
      options: [],
      format: nil
    ) as? [String: Any]
    XCTAssertEqual(
      info?["UISupportedInterfaceOrientations"] as? [String],
      ["UIInterfaceOrientationPortrait"]
    )
    XCTAssertEqual(
      info?["UISupportedInterfaceOrientations~ipad"] as? [String],
      [
        "UIInterfaceOrientationLandscapeLeft",
        "UIInterfaceOrientationLandscapeRight",
      ]
    )
    XCTAssertNil(info?["UIRequiresFullScreen"])
  }

}
