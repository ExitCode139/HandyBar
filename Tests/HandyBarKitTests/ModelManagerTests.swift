import XCTest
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

    /// Sample payload standing in for a downloadable model artifact.
    private static let downloadBytes = Data("downloadable-model-bytes".utf8)
    /// SHA-256 of `downloadBytes`, used as the manifest's expected hash.
    private static let downloadSHA = "3da2fd7194b3787cfdd811c997e9e2c061d5cb0b9ac3c7bf9174dcde4093ba64"
    /// Payload whose hash differs from the manifest's — stands in for a
    /// corrupted download.
    private static let corruptedBytes = Data("corrupted-download-bytes".utf8)

    private static let manifestJSON = """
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
          "sha256": "3da2fd7194b3787cfdd811c997e9e2c061d5cb0b9ac3c7bf9174dcde4093ba64",
          "sizeBytes": 2400000,
          "sourceURL": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.1/realesr-general-x4v3.pth",
          "license": "BSD-3"
        }
      ]
    }
    """

    private var cacheDirectory: URL!
    private var manifest: ModelManifest!

    override func setUp() {
        super.setUp()
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandyBar-ModelManagerTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        manifest = try! JSONDecoder().decode(ModelManifest.self, from: Data(Self.manifestJSON.utf8))
        MockURLProtocol.stub = nil
        MockURLProtocol.requestCount = 0
    }

    override func tearDown() {
        MockURLProtocol.stub = nil
        MockURLProtocol.requestCount = 0
        try? FileManager.default.removeItem(at: cacheDirectory)
        super.tearDown()
    }

    private func makeManager(bundledLocator: @escaping (String) -> URL? = { _ in nil }) -> ModelManager {
        ModelManager(manifest: manifest,
                     bundledLocator: bundledLocator,
                     cacheDirectory: cacheDirectory,
                     session: makeMockSession())
    }

    private var downloadCacheURL: URL {
        cacheDirectory.appendingPathComponent("RealESRGAN_general_x4v3.mlmodelc")
    }

    // MARK: - Tests

    /// The v1 manifest decodes with every field, including the `precision`
    /// field added up front (controller ruling: no schema change in Task 5).
    func test_manifest_decodes_v1() throws {
        let decoded = try JSONDecoder().decode(ModelManifest.self, from: Data(Self.manifestJSON.utf8))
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
        XCTAssertEqual(general.sha256, Self.downloadSHA)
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

    /// A successful download verifies the SHA-256 and writes the cache file.
    func test_download_success_verifies_sha_and_writes_cache() async throws {
        MockURLProtocol.stub = MockURLProtocol.Stub(data: Self.downloadBytes)
        let manager = makeManager()

        let url = try await manager.modelURL(for: "general-x4v3")
        XCTAssertEqual(url, downloadCacheURL)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)
        let cached = try Data(contentsOf: downloadCacheURL)
        XCTAssertEqual(cached, Self.downloadBytes)
    }

    /// Review Focus #5: a hash mismatch errors out and leaves no cache file
    /// (and no tmp debris) behind — after at most 2 attempts.
    func test_download_hash_mismatch_errors_and_leaves_no_cache_file() async throws {
        MockURLProtocol.stub = MockURLProtocol.Stub(data: Self.corruptedBytes)
        let manager = makeManager()

        do {
            _ = try await manager.modelURL(for: "general-x4v3")
            XCTFail("expected a hash-mismatch error for corrupted download data")
        } catch let error as ModelManagerError {
            guard case ModelManagerError.hashMismatch(let id) = error else {
                return XCTFail("expected .hashMismatch, got \(error)")
            }
            XCTAssertEqual(id, "general-x4v3")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: downloadCacheURL.path))
        let debris = try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)
        XCTAssertEqual(debris, [])
        XCTAssertEqual(MockURLProtocol.requestCount, 2)  // max 2 attempts, no more
    }

    /// A cache file that already passes SHA-256 verification is used as-is —
    /// zero network requests.
    func test_cached_valid_model_skips_network() async throws {
        try Self.downloadBytes.write(to: downloadCacheURL)
        // If the manager ignored the cache, the stub data would fail hashing.
        MockURLProtocol.stub = MockURLProtocol.Stub(data: Self.corruptedBytes)
        let manager = makeManager()

        let url = try await manager.modelURL(for: "general-x4v3")
        XCTAssertEqual(url, downloadCacheURL)
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
        XCTAssertEqual(try Data(contentsOf: downloadCacheURL), Self.downloadBytes)
    }
}