import Darwin
import Foundation

/// Leased to one reader at a time. Loading is deferred until Vision actually fails.
/// Only use the matching library from the CLI's known Homebrew installation.
/// Custom executables, language data overrides and unavailable symbols keep using Process.
final class TesseractSession {
    /// Borrow only after acquiring a scan slot. Readers doing native text
    /// work must not each hold a separate copy of the language model.
    final class Pool: @unchecked Sendable {
        private let executable: URL
        private let lock = NSLock()
        private var available: [TesseractSession] = []

        init(executable: URL) { self.executable = executable }

        func take() -> TesseractSession {
            lock.withLock { available.popLast() } ?? TesseractSession(executable: executable)
        }

        func release(_ session: TesseractSession) {
            lock.withLock { available.append(session) }
        }
    }

    private let executable: URL
    private lazy var engine = Engine(executable: executable)

    init(executable: URL) {
        self.executable = executable
    }

    func recognize(executable: URL, raster: ScanTextFallback.Raster, dpi: Int, mode: Int) -> String? {
        guard executable == self.executable,
              let w = Int32(exactly: raster.width), let h = Int32(exactly: raster.height),
              let row = Int32(exactly: raster.stride), let resolution = Int32(exactly: dpi),
              let segmentation = Int32(exactly: mode), let engine else { return nil }
        let api = engine.api
        defer { engine.clear(api) }
        engine.reset(api)
        let whitelist = mode == 7 ? "0123456789()" : ""
        guard engine.setVariable(api, "tessedit_char_whitelist", whitelist) != 0,
              engine.setVariable(api, "user_defined_dpi", String(dpi)) != 0 else { return nil }
        engine.setMode(api, segmentation)
        // SetImage copies synchronously into a Pix. Release the provider
        // copy before the much larger recognition scratch space is allocated.
        guard raster.withBytes({ engine.setImage(api, $0, w, h, 1, row) }) else { return nil }
        engine.setResolution(api, resolution)
        guard engine.run(api, nil) == 0, let result = engine.tsv(api, 0) else { return nil }
        defer { engine.freeText(result) }
        return String(validatingUTF8: result)
    }

    static func installation(for executable: URL) -> URL? {
        guard executable.isFileURL,
              ["/opt/homebrew/bin/tesseract", "/usr/local/bin/tesseract"].contains(executable.path),
              ProcessInfo.processInfo.environment["TESSDATA_PREFIX"] == nil else { return nil }
        let binary = executable.resolvingSymlinksInPath()
        let keg = binary.deletingLastPathComponent().deletingLastPathComponent()
        let prefix = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard keg.deletingLastPathComponent().path == prefix.appendingPathComponent("Cellar/tesseract").path,
              keg.lastPathComponent.hasPrefix("5."), binary.path == keg.appendingPathComponent("bin/tesseract").path,
              FileManager.default.isExecutableFile(atPath: binary.path),
              FileManager.default.isReadableFile(atPath: keg.appendingPathComponent("share/tessdata/eng.traineddata").path)
        else { return nil }
        return keg
    }

    // Tesseract 5 capi.h. Resolve the complete interface before allocating an API handle.
    private final class Engine {
        typealias Handle = OpaquePointer
        typealias CString = UnsafePointer<CChar>
        typealias Create = @convention(c) () -> Handle?
        typealias Initialize = @convention(c) (Handle, CString, CString) -> Int32
        typealias Action = @convention(c) (Handle) -> Void
        typealias SetInt = @convention(c) (Handle, Int32) -> Void
        typealias SetVariable = @convention(c) (Handle, CString, CString) -> Int32
        typealias SetImage = @convention(c) (Handle, UnsafePointer<UInt8>, Int32, Int32, Int32, Int32) -> Void
        typealias Run = @convention(c) (Handle, UnsafeMutableRawPointer?) -> Int32
        typealias Text = @convention(c) (Handle, Int32) -> CString?
        typealias FreeText = @convention(c) (CString) -> Void

        let library: UnsafeMutableRawPointer
        let api: Handle
        let destroy, clear, reset: Action
        let setMode, setResolution: SetInt
        let setVariable: SetVariable
        let setImage: SetImage
        let run: Run
        let tsv: Text
        let freeText: FreeText

        init?(executable: URL) {
            guard let keg = TesseractSession.installation(for: executable) else { return nil }
            let path = keg.appendingPathComponent("lib/libtesseract.5.dylib")
            guard path.resolvingSymlinksInPath().path == path.path,
                  let library = dlopen(path.path, RTLD_LOCAL | RTLD_NOW | RTLD_FIRST) else { return nil }
            func symbol<T>(_ name: String, _: T.Type) -> T? {
                dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
            }
            guard let create = symbol("TessBaseAPICreate", Create.self),
                  let initialize = symbol("TessBaseAPIInit3", Initialize.self),
                  let destroy = symbol("TessBaseAPIDelete", Action.self),
                  let clear = symbol("TessBaseAPIClear", Action.self),
                  let reset = symbol("TessBaseAPIClearAdaptiveClassifier", Action.self),
                  let setMode = symbol("TessBaseAPISetPageSegMode", SetInt.self),
                  let setResolution = symbol("TessBaseAPISetSourceResolution", SetInt.self),
                  let setVariable = symbol("TessBaseAPISetVariable", SetVariable.self),
                  let setImage = symbol("TessBaseAPISetImage", SetImage.self),
                  let run = symbol("TessBaseAPIRecognize", Run.self),
                  let tsv = symbol("TessBaseAPIGetTsvText", Text.self),
                  let freeText = symbol("TessDeleteText", FreeText.self),
                  let api = create() else { dlclose(library); return nil }
            guard initialize(api, keg.appendingPathComponent("share/tessdata").path, "eng") == 0 else {
                destroy(api)
                dlclose(library)
                return nil
            }
            self.library = library
            self.api = api
            self.destroy = destroy
            self.clear = clear
            self.reset = reset
            self.setMode = setMode
            self.setResolution = setResolution
            self.setVariable = setVariable
            self.setImage = setImage
            self.run = run
            self.tsv = tsv
            self.freeText = freeText
        }

        deinit {
            destroy(api)
            dlclose(library)
        }
    }
}
