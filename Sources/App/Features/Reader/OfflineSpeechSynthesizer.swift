import Foundation

// 己阅 v2 第一版：离线 MeloTTS 引擎（sherpa-onnx 二进制）未打包，
// 入口保留提示；系统语音与在线 TTS 正常可用。后续版本按需下载。
actor OfflineSpeechSynthesizer {
    static let shared = OfflineSpeechSynthesizer()
    static let engineTag = "builtin:melo"
    static let engineName = "离线中文语音（MeloTTS）"

    enum InstallationState: Equatable, Sendable {
        case checking, unavailable, downloading(Int64), verifying, installed, failed(String)

        var isInstalled: Bool { self == .installed }
    }

    struct ModelFile: Sendable {
        let path: String
        let bytes: Int64
        let checksum: String
    }

    static let defaultMirrors: [URL] = []
    static let defaultFiles: [ModelFile] = []
    static let downloadByteCount: Int64 = 0

    enum OfflineError: LocalizedError {
        case unavailable
        var errorDescription: String? { "离线语音引擎未打包，请先用系统语音或在线 TTS。" }
    }

    func currentInstallationState() -> InstallationState { .unavailable }

    func installationUpdates() -> AsyncStream<InstallationState> {
        AsyncStream { continuation in
            continuation.yield(.unavailable)
            continuation.finish()
        }
    }

    func cancelInstallation() {}

    func install() async throws {
        throw OfflineError.unavailable
    }

    func audio(text: String, rate: Int, followsSystemRate: Bool) throws -> Data {
        throw OfflineError.unavailable
    }
}
