import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var media: MediaHostImpl?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let app = engineBridge.applicationRegistrar
    let host = MediaHostImpl(messenger: app.messenger(), textures: app.textures())
    MediaHostSetup.setUp(binaryMessenger: app.messenger(), api: host)
    media = host
  }
}
