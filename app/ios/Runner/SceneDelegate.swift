import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

private final class _GeometryStreamHandler: NSObject, FlutterStreamHandler {
  weak var owner: ReaderFlutterViewController?

  init(owner: ReaderFlutterViewController) {
    self.owner = owner
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    owner?.attachGeometrySink(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    owner?.detachGeometrySink()
    return nil
  }
}

// Each Flutter window owns its geometry subscription and reports in UIKit points.
final class ReaderFlutterViewController: FlutterViewController {
  private var geometryChannel: FlutterEventChannel?
  private var geometrySink: FlutterEventSink?
  private var previousGeometry: NSDictionary?

  override func viewDidLoad() {
    super.viewDidLoad()
    let channel = FlutterEventChannel(
      name: "io.github.troyt666.jfzreader/window_geometry", binaryMessenger: binaryMessenger)
    geometryChannel = channel
    channel.setStreamHandler(_GeometryStreamHandler(owner: self))
  }

  deinit {
    geometryChannel?.setStreamHandler(nil)
  }

  fileprivate func attachGeometrySink(_ events: @escaping FlutterEventSink) {
    geometrySink = events
    previousGeometry = nil
    if view.bounds.size != .zero {
      publishGeometry()
    }
    view.setNeedsUpdateConstraints()
  }

  fileprivate func detachGeometrySink() {
    geometrySink = nil
  }

  override func updateViewConstraints() {
    super.updateViewConstraints()
    publishGeometry()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    publishGeometry()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    publishGeometry()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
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
