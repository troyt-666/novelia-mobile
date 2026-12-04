import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

// Each Flutter window owns its geometry subscription and reports in UIKit points.
final class ReaderFlutterViewController: FlutterViewController, FlutterStreamHandler {
  private var geometryChannel: FlutterEventChannel?
  private var geometrySink: FlutterEventSink?
  private var previousGeometry: NSDictionary?

  override func viewDidLoad() {
    super.viewDidLoad()
    let channel = FlutterEventChannel(
      name: "io.github.troyt666.jfzreader/window_geometry", binaryMessenger: binaryMessenger)
    geometryChannel = channel
    channel.setStreamHandler(self)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    geometrySink = events
    previousGeometry = nil
    view.setNeedsUpdateConstraints()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    geometrySink = nil
    return nil
  }

  override func updateViewConstraints() {
    super.updateViewConstraints()
    publishGeometry()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    publishGeometry()
  }

  private func publishGeometry() {
    guard let sink = geometrySink else { return }
    let geometry = JFZWindowGeometry(view) as NSDictionary
    guard previousGeometry != geometry else { return }
    previousGeometry = geometry
    sink(geometry)
  }
}
