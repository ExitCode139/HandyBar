import Foundation
import HandyBarKit

/// Shared discovery helpers for Task 6's engine tests: repo root, committed
/// fixtures, on-disk models (tests skip when a model is absent — CI wiring
/// comes with Task 10), and the manifest's precision field (the parity gate's
/// source of truth: fp32 → PSNR, fp16 → SSIM).
enum EngineTestSupport {
    /// Repo root: walk up from `filePath` (defaults to the caller's file)
    /// looking for `project.yml`.
    static func repoRoot(fromFile filePath: String = #filePath) -> URL {
        var dir = URL(fileURLWithPath: filePath).deletingLastPathComponent()
        for _ in 0..<10 {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("project.yml").path) {
                return dir
            }
            dir = dir.deletingLastPathComponent()
        }
        fatalError("could not locate repo root from \(filePath)")
    }

    /// `Fixtures/` at the repo root (gradient input + committed goldens).
    static var fixturesDirectory: URL {
        repoRoot().appendingPathComponent("Fixtures", isDirectory: true)
    }

    /// `Sources/HandyBar/Resources/Models/<fileName>` when it exists, else nil.
    static func modelURL(named fileName: String) -> URL? {
        let url = repoRoot()
            .appendingPathComponent("Sources/HandyBar/Resources/Models", isDirectory: true)
            .appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Precision recorded in `ModelManifest.json` for `modelID`
    /// (e.g. `"fp32"` / `"fp16"`); throws `UpscaleError.modelNotFound` when
    /// the manifest has no such entry.
    static func manifestPrecision(of modelID: String) throws -> String {
        let url = repoRoot().appendingPathComponent("Sources/HandyBar/Resources/ModelManifest.json")
        let data = try Data(contentsOf: url)
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        guard let entry = manifest.models.first(where: { $0.id == modelID }) else {
            throw UpscaleError.modelNotFound(modelID)
        }
        return entry.precision
    }
}