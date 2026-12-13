import XCTest
import CryptoKit
import HandyBarKit

final class ModelManagerTests: XCTestCase {

    // MARK: - Mock transport

    /// URLProtocol that serves a prepared stub and counts requests.
    /// XCTest runs test methods serially within a class, so plain statics
    /// are safe here; `setUp`/`tearDown` reset them around every test.
    private final class MockURLProtocol: URLProtocol {
        struct Stub {
            var data: Data
            var statusCode: Int = 200
            var error: Error?
        }

        static var stub: Stub?
        static var requestCount = 0

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            MockURLProtocol.requestCount += 1
            guard let stub = MockURLProtocol.stub else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            if let error = stub.error {
                client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let response = HTTPURLResponse(url: request.url ?? URL(string: "https://example.invalid")!,
                                           statusCode: stub.statusCode,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func makeMockSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    // MARK: - Fixtures

    /// The downloadable model's artifact name; release zips wrap it as
    /// `<artifactName>/...` (controller ruling C: downloads are zip-based).
    private static let artifactName = "RealESRGAN_general_x4v3.mlmodelc"
    /// File stored inside the test artifact zip.
    private static let artifactFileContents = Data("downloadable-model-bytes".utf8)
    /// Payload whose hash differs from the manifest's — stands in for a
    /// corrupted download.
    private static let corruptedBytes = Data("corrupted-download-bytes".utf8)

    /// Manifest template; `__DOWNLOAD_SHA__` is replaced with the SHA-256 of
    /// the zip the mock serves (the manifest records the ZIP asset's hash).
    private static let manifestTemplate = """
    {
      "version": 1,
      "models": [
        {
          "id": "x4plus",
          "fileName": "RealESRGAN_x4plus.mlmodelc",
          "kind": "bundled",
          "precision": "fp16",
          "sha256": "e3d40174329298500353ee289dfca0b8579be9c99524f032cec1ff035c409b8f",
          "sizeBytes": 33000000,
          "sourceURL": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.1/RealESRGAN_x4plus.pth",
          "license": "BSD-3"
        },
        {
          "id": "anime-6b",
          "fileName": "RealESRGAN_anime_6B.mlmodelc",
          "kind": "bundled",
          "precision": "fp16",
          "sha256": "e3d40174329298500353ee289dfca0b8579be9c99524f032cec1ff035c409b8f",
          "sizeBytes": 9000000,
          "sourceURL": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.1/RealESRGAN_anime_6B.pth",
          "license": "BSD-3"
        },
        {
          "id": "general-x4v3",
          "fileName": "RealESRGAN_general_x4v3.mlmodelc",
          "kind": "download",
          "precision": "fp16",
          "sha256": "__DOWNLOAD_SHA__",
          "sizeBytes": 2400000,
          "sourceURL": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.1/realesr-general-x4v3.pth",
          "license": "BSD-3"
        }
      ]
    }
    """

    private func makeManifest(zipSHA: String) throws -> ModelManifest {
        let json = Self.manifestTemplate
            .replacingOccurrences(of: "__DOWNLOAD_SHA__", with: zipSHA)
        return try JSONDecoder().decode(ModelManifest.self, from: Data(json.utf8))
    }

    /// Builds a real zip (via /usr/bin/zip) containing
    /// `<artifactName>/weights.bin` — the same layout release zips use.
    private func buildArtifactZip() throws -> Data {
        let stage = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandyBar-ZipStage-\(UUID().uuidString)")
        let artifactDir = stage.appendingPathComponent(Self.artifactName)
        try FileManager.default.createDirectory(at: artifactDir, withIntermediateDirectories: true)
        try Self.artifactFileContents.write(to: artifactDir.appendingPathComponent("weights.bin"))

        let zipURL = stage.appendingPathComponent("artifact.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = stage
        process.arguments = ["-q", "-r", zipURL.path, Self.artifactName]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "failed to build the test zip fixture")

        let data = try Data(contentsOf: zipURL)
        try? FileManager.default.removeItem(at: stage)
        return data
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var cacheDirectory: URL!
    private var manifest: ModelManifest!

    /// The extracted artifact directory the manager must produce/return.
    private var artifactURL: URL {
        cacheDirectory.appendingPathComponent(Self.artifactName)
    }

    /// The receipt file recording which zip asset the artifact came from.
    private var receiptURL: URL {
        cacheDirectory.appendingPathComponent("\(Self.artifactName).receipt")
    }

    override func setUp() {
        super.setUp()
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandyBar-ModelManagerTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        // Placeholder download hash; download tests rebuild the manifest with
        // the real zip hash.
        manifest = try! makeManifest(zipSHA: "3da2fd7194b3787cfdd811c997e9e2c061d5cb0b9ac3c7bf9174dcde4093ba64")
        MockURLProtocol.stub = nil
        MockURLProtocol.requestCount = 0
    }

    override func tearDown() {
        MockURLProtocol.stub = nil
        MockURLProtocol.requestCount = 0
        try? FileManager.default.removeItem(at: cacheDirectory)
        super.tearDown()
    }

    private func makeManager(manifest: ModelManifest? = nil,
                             bundledLocator: @escaping (String) -> URL? = { _ in nil }) -> ModelManager {
        ModelManager(manifest: manifest ?? self.manifest!,
                     bundledLocator: bundledLocator,
                     cacheDirectory: cacheDirectory,
                     session: makeMockSession())
    }

    private func receiptText() throws -> String {
        try String(contentsOf: receiptURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Tests

    /// The v1 manifest decodes with every field, including the `precision`
    /// field added up front (controller ruling: no schema change in Task 5).
    func test_manifest_decodes_v1() throws {
        let decoded = try JSONDecoder().decode(
            ModelManifest.self, from: Data(Self.manifestTemplate.utf8))
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.models.count, 3)

        let x4plus = try XCTUnwrap(decoded.models.first { $0.id == "x4plus" })
        XCTAssertEqual(x4plus.fileName, "RealESRGAN_x4plus.mlmodelc")
        XCTAssertEqual(x4plus.kind, "bundled")
        XCTAssertEqual(x4plus.precision, "fp16")
        XCTAssertEqual(x4plus.sizeBytes, 33000000)
        XCTAssertEqual(x4plus.license, "BSD-3")
        XCTAssertFalse(x4plus.sourceURL.isEmpty)

        let general = try XCTUnwrap(decoded.models.first { $0.id == "general-x4v3" })
        XCTAssertEqual(general.kind, "download")
        XCTAssertEqual(general.precision, "fp16")
        XCTAssertFalse(general.sha256.isEmpty)
    }

    /// Unknown ids throw `UpscaleError.modelNotFound(id)`; known ids resolve.
    func test_entry_unknown_id_throws_modelNotFound() throws {
        let manager = makeManager()
        XCTAssertThrowsError(try manager.entry(for: "nonexistent")) { error in
            guard case UpscaleError.modelNotFound(let id) = error else {
                return XCTFail("expected .modelNotFound, got \(error)")
            }
            XCTAssertEqual(id, "nonexistent")
        }
        XCTAssertNoThrow(try manager.entry(for: "x4plus"))
        XCTAssertNoThrow(try manager.entry(for: "general-x4v3"))
    }

    /// Bundled models resolve through the injected locator (fileName → URL)
    /// without touching the network; a locator miss throws `.modelNotFound`.
    func test_bundled_resolves_via_locator() async throws {
        var lookedUp: [String] = []
        let bundleURL = cacheDirectory.appendingPathComponent("RealESRGAN_x4plus.mlmodelc")
        let manager = makeManager(bundledLocator: { fileName in
            lookedUp.append(fileName)
            return bundleURL
        })

        let url = try await manager.modelURL(for: "x4plus")
        XCTAssertEqual(url, bundleURL)
        XCTAssertEqual(lookedUp, ["RealESRGAN_x4plus.mlmodelc"])
        XCTAssertEqual(MockURLProtocol.requestCount, 0)

        let missingManager = makeManager()  // locator always returns nil
        do {
            _ = try await missingManager.modelURL(for: "x4plus")
            XCTFail("expected .modelNotFound when the locator misses")
        } catch let error as UpscaleError {
            guard case UpscaleError.modelNotFound(let id) = error else {
                return XCTFail("expected .modelNotFound, got \(error)")
            }
            XCTAssertEqual(id, "x4plus")
        }
    }

    /// A successful download verifies the zip's SHA-256, extracts the artifact
    /// into the cache, and writes a receipt recording the zip-asset hash.
    func test_download_success_verifies_sha_and_writes_cache() async throws {
        let zip = try buildArtifactZip()
        MockURLProtocol.stub = MockURLProtocol.Stub(data: zip)
        let manager = makeManager(manifest: try makeManifest(zipSHA: sha256Hex(zip)))

        let url = try await manager.modelURL(for: "general-x4v3")
        // Compare filesystem paths, not URL equality: on recent Foundation a
        // file URL built while its directory already exists carries a trailing
        // slash in absoluteString (and != the slash-less form) even though both
        // point at the same location. `.path` is the location that matters.
        XCTAssertEqual(url.path, artifactURL.path)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        // The zip was extracted into the cache...
        let weights = try Data(contentsOf: artifactURL.appendingPathComponent("weights.bin"))
        XCTAssertEqual(weights, Self.artifactFileContents)
        // ...and the receipt records the zip-asset hash it came from.
        XCTAssertEqual(try receiptText(), sha256Hex(zip))
        // Finding 1: the success path must not leak tmp debris — after a
        // successful download the cache holds ONLY the artifact dir + receipt.
        let entries = try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)
        XCTAssertEqual(Set(entries), Set([Self.artifactName, "\(Self.artifactName).receipt"]))
    }

    /// Review Focus #5: a hash mismatch errors out and leaves no cache state
    /// behind — no artifact, no receipt, no tmp debris — after at most 2 attempts.
    func test_download_hash_mismatch_errors_and_leaves_no_cache_file() async throws {
        let zip = try buildArtifactZip()
        // Manifest expects the real zip's hash; the stub serves different bytes.
        MockURLProtocol.stub = MockURLProtocol.Stub(data: Self.corruptedBytes)
        let manager = makeManager(manifest: try makeManifest(zipSHA: sha256Hex(zip)))

        do {
            _ = try await manager.modelURL(for: "general-x4v3")
            XCTFail("expected a hash-mismatch error for corrupted download data")
        } catch let error as ModelManagerError {
            guard case ModelManagerError.hashMismatch(let id) = error else {
                return XCTFail("expected .hashMismatch, got \(error)")
            }
            XCTAssertEqual(id, "general-x4v3")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: artifactURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: receiptURL.path))
        let debris = try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)
        XCTAssertEqual(debris, [])
        XCTAssertEqual(MockURLProtocol.requestCount, 2)  // max 2 attempts, no more
    }

    /// A cache that already passes verification (artifact + matching receipt)
    /// is used as-is — zero network requests.
    func test_cached_valid_model_skips_network() async throws {
        let zip = try buildArtifactZip()
        let zipSHA = sha256Hex(zip)
        // Pre-place a valid cache: extracted artifact + matching receipt.
        try FileManager.default.createDirectory(at: artifactURL, withIntermediateDirectories: true)
        try Data("cached-weights".utf8)
            .write(to: artifactURL.appendingPathComponent("weights.bin"))
        try zipSHA.write(to: receiptURL, atomically: true, encoding: .utf8)
        // If the manager ignored the cache, the stub data would fail hashing.
        MockURLProtocol.stub = MockURLProtocol.Stub(data: Self.corruptedBytes)
        let manager = makeManager(manifest: try makeManifest(zipSHA: zipSHA))

        let url = try await manager.modelURL(for: "general-x4v3")
        XCTAssertEqual(url.path, artifactURL.path)  // path, not URL equality (Foundation slash quirk)
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
        // Cache untouched.
        let weights = try Data(contentsOf: artifactURL.appendingPathComponent("weights.bin"))
        XCTAssertEqual(weights, Data("cached-weights".utf8))
    }

    /// An artifact whose receipt does not match the manifest (older release)
    /// is treated as stale: re-downloaded, re-extracted, receipt refreshed.
    func test_stale_receipt_triggers_redownload() async throws {
        let zip = try buildArtifactZip()
        let zipSHA = sha256Hex(zip)
        // Pre-place an artifact from an older release plus its stale receipt.
        try FileManager.default.createDirectory(at: artifactURL, withIntermediateDirectories: true)
        try Data("older-weights".utf8)
            .write(to: artifactURL.appendingPathComponent("weights.bin"))
        try sha256Hex(Data("older-model-release".utf8))
            .write(to: receiptURL, atomically: true, encoding: .utf8)
        MockURLProtocol.stub = MockURLProtocol.Stub(data: zip)
        let manager = makeManager(manifest: try makeManifest(zipSHA: zipSHA))

        let url = try await manager.modelURL(for: "general-x4v3")
        XCTAssertEqual(url.path, artifactURL.path)  // path, not URL equality (Foundation slash quirk)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)  // re-downloaded despite the artifact
        let weights = try Data(contentsOf: artifactURL.appendingPathComponent("weights.bin"))
        XCTAssertEqual(weights, Self.artifactFileContents)
        XCTAssertEqual(try receiptText(), zipSHA)
    }

    /// `entries` exposes the manifest's models in order — the upscaler window's
    /// model picker builds from it (Task 9 minor #1: a manifest change can't
    /// orphan or miss a picker option).
    func test_entries_exposes_manifest_models_in_order() throws {
        let manager = makeManager()
        XCTAssertEqual(manager.entries.map(\.id), ["x4plus", "anime-6b", "general-x4v3"])
        XCTAssertEqual(manager.entries, manager.entries) // Equatable passthrough sanity
        // An empty manifest yields no entries (the app's corrupt-manifest fallback).
        let empty = ModelManager(manifest: ModelManifest(version: 0, models: []),
                                 bundledLocator: { _ in nil },
                                 cacheDirectory: cacheDirectory)
        XCTAssertEqual(empty.entries, [])
    }

    /// The repo's committed `ModelManifest.json` decodes and injects into a
    /// `ModelManager` (Task 9 Step 1's wiring, verified at the Kit seam:
    /// app-level `Bundle.main` loading can't run in unit tests).
    func test_repo_manifest_decodes_and_injects_into_manager() throws {
        let url = EngineTestSupport.repoRoot()
            .appendingPathComponent("Sources/HandyBar/Resources/ModelManifest.json")
        let data = try Data(contentsOf: url)
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        let manager = makeManager(manifest: manifest)

        XCTAssertEqual(manager.entries.map(\.id), ["x4plus", "anime-6b", "general-x4v3"])
        let x4plus = try XCTUnwrap(manifest.models.first { $0.id == "x4plus" })
        XCTAssertEqual(x4plus.kind, "bundled")
        XCTAssertEqual(x4plus.precision, "fp32", "Task 5's parity winner is fp32")
        let general = try XCTUnwrap(manifest.models.first { $0.id == "general-x4v3" })
        XCTAssertEqual(general.kind, "download")
    }
}