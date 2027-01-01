// 원본 보호 (plan D3): 기존 파일을 처음 덮어쓰기 직전에 원본 사본을 한 번 만든다.
// 이후 변경 이력은 macOS 버전 기록(파일 > 이전 버전, VersionHistory.swift)에 남는다. 설정 키로 끌 수 있다.
// 앱 샌드박스(앱스토어 배포)에서는 원본 옆에 새 파일을 만들 수 없어서, 사본은 앱 전용 폴더
// `Application Support/한글스테이션/원본 백업/`에 둔다. 파일 > "원본 백업 폴더 열기"로 Finder에서 연다.
import AppKit
import CryptoKit

enum OrigBackup {
    static let defaultsKey = "CreateOrigBackup"

    /// 백업을 모아 두는 폴더 (샌드박스에서는 앱 컨테이너 안)
    static var folder: URL {
        _ = migrateOldFolder
        return base.appendingPathComponent("한글스테이션/원본 백업", isDirectory: true)
    }

    private static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// 0.21.27까지 앱 이름이 "한지"였다. 그때 만든 백업 폴더가 있으면 새 이름 폴더로 한 번 옮긴다.
    private static let migrateOldFolder: Void = {
        let fm = FileManager.default
        let old = base.appendingPathComponent("한지", isDirectory: true)
        let new = base.appendingPathComponent("한글스테이션", isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        try? fm.moveItem(at: old, to: new)
    }()

    /// `이름 (원래 위치 해시).orig.확장자` — 다른 폴더의 같은 이름 파일과 겹치지 않고, 같은 파일이면 늘 같은 이름
    static func backupURL(for url: URL, in folder: URL = folder) -> URL {
        let ext = url.pathExtension
        let name = url.deletingPathExtension().lastPathComponent
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        let tag = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("\(name) (\(tag)).orig").appendingPathExtension(ext)
    }

    static func ensure(for url: URL, defaults: UserDefaults = .standard, fileManager: FileManager = .default,
                       folder: URL = folder) throws {
        guard defaults.object(forKey: defaultsKey) as? Bool ?? true else { return }
        let backup = backupURL(for: url, in: folder)
        guard fileManager.fileExists(atPath: url.path), !fileManager.fileExists(atPath: backup.path) else { return }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try fileManager.copyItem(at: url, to: backup)
    }

    /// 파일 > 원본 백업 폴더 열기
    @MainActor static func revealFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
