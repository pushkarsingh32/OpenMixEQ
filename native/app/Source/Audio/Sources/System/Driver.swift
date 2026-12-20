//
//  Driver.swift
//  eqMac
//
//  Created by Roman Kisil on 30/10/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import AMCoreAudio
import CoreFoundation
import Version
import EmitterKit
import Shared

class Driver {
  static let installedDriverPath = "/Library/Audio/Plug-Ins/HAL/OpenMixEQ.driver"

  static var bundledDriverURL: URL? {
    return Bundle.main.resourceURL?.appendingPathComponent("Embedded/OpenMixEQ.driver")
  }

  static func check (_ completion: @escaping() -> Void) {
    if Driver.isInstalled && Driver.isCompatible {
      return completion()
    }
    let isIncompatible = Driver.isInstalled && !Driver.isCompatible
    Alert.withButtons(
      title: isIncompatible ? "Update the OpenMixEQ Audio Driver" : "Install the OpenMixEQ Audio Driver",
      message: "OpenMixEQ needs its audio driver in /Library/Audio/Plug-Ins/HAL to process system audio. macOS will ask for your password. Sound may stop for a few seconds while Core Audio restarts.",
      buttons: [isIncompatible ? "Update Driver" : "Install Driver", "Quit"]
    ) { buttonPressed in
      guard NSApplication.ModalResponse(buttonPressed) == .alertFirstButtonReturn else {
        return Application.quit()
      }
      install { installed in
        if installed {
          completion()
        } else {
          Alert.withButtons(
            title: "The audio driver was not installed",
            message: "The install was cancelled or failed. Open OpenMixEQ again to retry.",
            buttons: ["Quit"]
          ) { _ in Application.quit() }
        }
      }
    }
  }

  // Escapes a value for an AppleScript string literal; `quoted form of` then makes it shell-safe.
  private static func appleScriptLiteral (_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
  }

  static func install (_ completion: @escaping (Bool) -> Void) {
    guard let source = bundledDriverURL, FileManager.default.fileExists(atPath: source.path) else {
      Console.log("Bundled driver not found in app Resources/Embedded")
      return completion(false)
    }
    let src = appleScriptLiteral(source.path)
    let dst = appleScriptLiteral(installedDriverPath)
    let script = """
    set src to quoted form of \(src)
    set dst to quoted form of \(dst)
    do shell script "rm -rf " & dst & " && cp -R " & src & " " & dst & " && launchctl kickstart -k system/com.apple.audio.coreaudiod" with administrator privileges
    """
    DispatchQueue.global(qos: .userInitiated).async {
      var error: NSDictionary?
      NSAppleScript(source: script)?.executeAndReturnError(&error)
      if let error = error {
        Console.log("Driver install failed: \(error)")
        return DispatchQueue.main.async { completion(false) }
      }
      // Core Audio needs a moment to restart and publish the new device
      for _ in 0 ..< 40 {
        if Driver.isInstalled && Driver.isCompatible {
          return DispatchQueue.main.async { completion(true) }
        }
        Thread.sleep(forTimeInterval: 0.25)
      }
      DispatchQueue.main.async { completion(Driver.isInstalled && Driver.isCompatible) }
    }
  }

  private static var showChecks: Int = 0
  private static var showCheckQueue: DispatchQueue?

  static func show (_ completion: @escaping() -> Void) {
    if (hidden) {
      shown = true
      showChecks = 0
      showCheckQueue = DispatchQueue(label: "check-driver-shown", qos: .userInteractive)
      showCheckQueue!.asyncAfter(deadline: .now() + .milliseconds(500)) {
        return waitAndCheckForShown(completion)
      }
    } else {
      completion()
    }
  }
  private static func waitAndCheckForShown (_ completion: @escaping() -> Void) {
    showChecks += 1
    if (device == nil) {
      if (showChecks > 5) {
        return failedToShowPrompt()
      }
      showCheckQueue!.asyncAfter(deadline: .now() + .milliseconds(500)) {
        return waitAndCheckForShown(completion)
      }
      return
    }
    showCheckQueue = nil
    completion()
  }

  private static func failedToShowPrompt () {
    Alert.confirm(
    title: "Driver failed to activate", message: "Unfortunately the audio driver has failed to active. You can restart eqMac and try again or quit.", okText: "Try again", cancelText: "Quit") { restart in
      if restart {
        return Application.restart()
      } else {
        return Application.quit()
      }
    }
  }

  static var pluginId: AudioObjectID? {
    return AudioDevice.lookupIDByPluginBundleID(by: DRIVER_BUNDLE_ID)
  }
  
  static var isInstalled: Bool {
    get {
      return self.device != nil || self.pluginId != nil
    }
  }

  static var name: String {
    get {
      return device!.name
    }
    set {
      let size = Memory.sizeof(CFString.self)
      var name = newValue as CFString
      checkErr(AudioObjectSetPropertyData(Driver.device!.id, &EQMDeviceCustom.addresses.name, 0, nil, size, &name))
    }
  }

  static var latency: UInt32 {
    get {
      return Driver.device!.latency(direction: .playback)!
    }
    set {
      let size = Memory.sizeof(CFNumber.self)

      var newLatency = newValue
      var latency: CFNumber = CFNumberCreate(kCFAllocatorDefault, CFNumberType.sInt32Type, &newLatency)
      
      checkErr(AudioObjectSetPropertyData(Driver.device!.id, &EQMDeviceCustom.addresses.latency, 0, nil, size, &latency))
    }
  }

  static var shown: Bool {
    get {
      if Driver.device == nil { return false }
      var size: UInt32 = UInt32(MemoryLayout<CFBoolean>.size)
      
      var shownBool = kCFBooleanFalse
      
      let err = AudioObjectGetPropertyData(Driver.device!.id, &EQMDeviceCustom.addresses.shown, 0, nil, &size, &shownBool)
      if err == noErr {
        return CFBooleanGetValue(shownBool!)
      }
      
      // Workaround around a bug in the Driver where it wasn't aware of address
      return Driver.device!.canBeDefaultDevice(direction: .playback)
    }
    set {
      if Driver.device == nil { return }
      
      let size: UInt32 = UInt32(MemoryLayout<CFBoolean>.size)
      var shownBool: CFBoolean = newValue.cfBooleanValue
      
      checkErr(AudioObjectSetPropertyData(Driver.device!.id, &EQMDeviceCustom.addresses.shown, 0, nil, size, &shownBool))
    }
  }
  
  static var installedVersion: Version {
    if Driver.device == nil { return .null }
    var size: UInt32 = UInt32(MemoryLayout<CFString>.size)
    
    var version: CFString? = nil
    
    checkErr(AudioObjectGetPropertyData(Driver.device!.id, &EQMDeviceCustom.addresses.version, 0, nil, &size, &version))

    let verStr = version as String?
    return verStr != nil ? (Version(tolerant: verStr!) ?? .null) : .null
  }
  
  static var isCompatible: Bool {
    let compatibleRange = Constants.DRIVER_MINIMUM_VERSION ..< Version(2, 0, 0)
    return compatibleRange.contains(installedVersion)
  }
  
  static var hidden: Bool {
    get { return !shown }
    set { shown = !newValue }
  }
  
  static var device: AudioDevice? {
    return AudioDevice.lookup(by: Constants.DRIVER_DEVICE_UID)
  }
  
}

