import AVFoundation
import Speech

#if os(macOS)
import AppKit
import FlutterMacOS
#else
import Flutter
import UIKit
#endif

/// The `sshbox/speech` channel of lib/src/dictation.dart, one file for both
/// Runners: the system's recogniser, on the device only where Dart asks for
/// that. It calls Dart with `level` (0 to 1), `text` (a piece of what was
/// said, and whether it is done) and `failed`. The words are never logged.
final class SpeechChannel: NSObject {
  private static var shared: SpeechChannel?

  private let channel: FlutterMethodChannel
  private let recognizer = SFSpeechRecognizer()
  private var engine: AVAudioEngine?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var onDevice = true
  /// Answers Dart's `stop` once the last words are in.
  private var stopped: FlutterResult?
  /// Counts the listens, so that a late answer of one is not taken for the next.
  private var round = 0

  /// Once: a Mac's windows share one engine, and one microphone.
  static func register(with messenger: FlutterBinaryMessenger) {
    guard shared == nil else { return }
    let channel = FlutterMethodChannel(name: "sshbox/speech", binaryMessenger: messenger)
    let speech = SpeechChannel(channel)
    shared = speech
    channel.setMethodCallHandler { call, result in speech.answer(call, result) }
  }

  private init(_ channel: FlutterMethodChannel) {
    self.channel = channel
  }

  private func answer(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "support":
      result([
        "device": recognizer?.supportsOnDeviceRecognition ?? false,
        "system": recognizer != nil,
      ])
    case "start":
      let arguments = call.arguments as? [String: Any]
      start(onDevice: arguments?["onDevice"] as? Bool ?? true, result)
    case "stop":
      stop(result)
    case "cancel":
      end()
      result(nil)
    case "openSettings":
      openSettings()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(onDevice: Bool, _ result: @escaping FlutterResult) {
    end()
    let wanted = round
    SFSpeechRecognizer.requestAuthorization { status in
      guard status == .authorized else {
        DispatchQueue.main.async { result(FlutterError(code: "denied", message: nil, details: nil)) }
        return
      }
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        DispatchQueue.main.async {
          if !granted {
            result(FlutterError(code: "denied", message: nil, details: nil))
          } else if wanted != self.round {
            result(nil)
          } else {
            self.onDevice = onDevice
            do {
              try self.listen()
              result(nil)
            } catch {
              self.end()
              result(
                FlutterError(code: "failed", message: error.localizedDescription, details: nil))
            }
          }
        }
      }
    }
  }

  private struct Unable: LocalizedError {
    let errorDescription: String?
  }

  private func listen() throws {
    guard let recognizer, recognizer.isAvailable else {
      throw Unable(errorDescription: "Speech recognition is not available right now.")
    }
    // Never to the network unless the system's service was chosen.
    if onDevice && !recognizer.supportsOnDeviceRecognition {
      throw Unable(errorDescription: "This device cannot recognise speech on its own.")
    }
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement, options: .duckOthers)
    try session.setActive(true, options: .notifyOthersOnDeactivation)
    #endif
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw Unable(errorDescription: "No microphone.")
    }
    self.engine = engine
    recognise()
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
      self?.heard(buffer)
    }
    engine.prepare()
    try engine.start()
  }

  /// One recognition; the service ends one on its own after about a minute, and
  /// the next takes over while the microphone stays open.
  private func recognise() {
    guard let recognizer else { return }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.requiresOnDeviceRecognition = onDevice
    self.request = request
    let round = self.round
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      DispatchQueue.main.async {
        self?.recognised(result, error, round: round, request: request)
      }
    }
  }

  private func recognised(
    _ result: SFSpeechRecognitionResult?, _ error: Error?, round: Int,
    request: SFSpeechAudioBufferRecognitionRequest
  ) {
    guard round == self.round, request === self.request else { return }
    if let result {
      // Metadata comes with the end of an utterance; after a pause the
      // on-device recogniser starts its words afresh.
      var done = result.isFinal
      if #available(macOS 11.3, iOS 14.5, *) {
        done = done || result.speechRecognitionMetadata != nil
      }
      channel.invokeMethod(
        "text", arguments: ["text": result.bestTranscription.formattedString, "done": done])
      if result.isFinal {
        if stopped != nil { finished() } else { recognise() }
      }
    } else if let error {
      if stopped != nil {
        finished()
      } else if (error as NSError).code == 1110 || (error as NSError).code == 216 {
        // Nothing heard, or the recognition ran out: listen on.
        recognise()
      } else {
        channel.invokeMethod("failed", arguments: error.localizedDescription)
      }
    }
  }

  private func heard(_ buffer: AVAudioPCMBuffer) {
    request?.append(buffer)
    guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
    var sum: Float = 0
    for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
    let rms = (sum / Float(buffer.frameLength)).squareRoot()
    // -50 dB and below is silence, -10 dB is as loud as the line goes.
    let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 40))
    DispatchQueue.main.async { self.channel.invokeMethod("level", arguments: Double(level)) }
  }

  private func stop(_ result: @escaping FlutterResult) {
    guard task != nil else {
      end()
      return result(nil)
    }
    stopped = result
    closeMicrophone()
    request?.endAudio()
    let round = self.round
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      if self?.round == round { self?.finished() }
    }
  }

  private func finished() {
    let result = stopped
    stopped = nil
    end()
    result?(nil)
  }

  private func closeMicrophone() {
    guard let engine else { return }
    self.engine = nil
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    #if os(iOS)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
  }

  private func end() {
    round += 1
    closeMicrophone()
    task?.cancel()
    task = nil
    request = nil
    stopped?(nil)
    stopped = nil
  }

  private func openSettings() {
    #if os(macOS)
    let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    #else
    if let url = URL(string: UIApplication.openSettingsURLString) {
      UIApplication.shared.open(url)
    }
    #endif
  }
}
