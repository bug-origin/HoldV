import Foundation

/// Strict semantic version (`major.minor.patch[-prerelease]`) with deterministic ordering.
public struct SemanticVersion: Equatable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public var normalizedString: String {
        if let prerelease, !prerelease.isEmpty {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public var description: String { normalizedString }

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        self.prerelease = (prerelease?.isEmpty == false) ? prerelease : nil
    }

    public init?(parsing raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        // Strip optional build metadata (+...)
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }

        let corePart: String
        let prereleasePart: String?
        if let dashIdx = s.firstIndex(of: "-") {
            corePart = String(s[..<dashIdx])
            let pre = String(s[s.index(after: dashIdx)...])
            prereleasePart = pre.isEmpty ? nil : pre
        } else {
            corePart = s
            prereleasePart = nil
        }

        let segments = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.count <= 3 else { return nil }

        var nums: [Int] = []
        for seg in segments {
            guard !seg.isEmpty, seg.allSatisfy({ $0.isASCII && $0.isNumber }), let val = Int(seg) else {
                return nil
            }
            nums.append(val)
        }

        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
        self.prerelease = prereleasePart
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // Stable release is always newer than any pre-release of the same core version
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (let l?, let r?):
            return l.localizedStandardCompare(r) == .orderedAscending
        }
    }
}

/// Parsed metadata for a published GitHub Release ready for verification and installation.
public struct GitHubReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let zipAssetURL: URL
    public let zipAssetName: String
    public let zipAssetSize: Int64
    public let checksumAssetURL: URL?
    public let publishedAt: Date?

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        releaseNotes: String,
        htmlURL: URL,
        zipAssetURL: URL,
        zipAssetName: String,
        zipAssetSize: Int64,
        checksumAssetURL: URL? = nil,
        publishedAt: Date? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.zipAssetURL = zipAssetURL
        self.zipAssetName = zipAssetName
        self.zipAssetSize = zipAssetSize
        self.checksumAssetURL = checksumAssetURL
        self.publishedAt = publishedAt
    }
}

public enum GitHubUpdateParserError: Error, Equatable, LocalizedError, Sendable {
    case invalidJSON
    case draftOrPrereleaseSkipped
    case invalidVersionTag(String)
    case missingDownloadAsset
    case untrustedDownloadURL(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            L10n.pick(
                zh: "无法解析 GitHub 发布信息",
                en: "Unable to parse GitHub release metadata",
                ja: "GitHub リリース情報を解析できませんでした",
                ko: "GitHub 릴리스 정보를 해석할 수 없습니다",
                es: "No se pudo analizar la información de la versión de GitHub"
            )
        case .draftOrPrereleaseSkipped:
            L10n.pick(
                zh: "当前最新版本为预览版，已自动跳过",
                en: "Latest release is a prerelease and was skipped",
                ja: "最新バージョンはプレリリースのためスキップしました",
                ko: "최신 버전이 프리릴리스여서 건너뛰었습니다",
                es: "La versión más reciente es preliminar y se omitió"
            )
        case .invalidVersionTag(let tag):
            L10n.pick(
                zh: "无法识别的版本号：\(tag)",
                en: "Unrecognized version tag: \(tag)",
                ja: "認識できないバージョン番号：\(tag)",
                ko: "인식할 수 없는 버전 태그: \(tag)",
                es: "Etiqueta de versión no reconocida: \(tag)"
            )
        case .missingDownloadAsset:
            L10n.pick(
                zh: "该版本尚未附带 macOS 安装包（.zip）",
                en: "This release does not include a macOS package (.zip)",
                ja: "このリリースには macOS パッケージ（.zip）が含まれていません",
                ko: "이 릴리스에 macOS 패키지(.zip)가 포함되어 있지 않습니다",
                es: "Esta versión no incluye un paquete para macOS (.zip)"
            )
        case .untrustedDownloadURL:
            L10n.pick(
                zh: "检测到非 GitHub 官方安全下载链接，已拒绝",
                en: "Blocked an untrusted download URL outside GitHub",
                ja: "GitHub 公式以外のダウンロード URL を検出しブロックしました",
                ko: "신뢰할 수 없는 GitHub 외부 다운로드 URL을 차단했습니다",
                es: "Se bloqueó un enlace de descarga no oficial fuera de GitHub"
            )
        }
    }
}

/// Pure parser & security validator for GitHub Releases API responses and SHA256SUMS manifests.
public enum GitHubUpdateParser {
    private static let allowedHostSuffixes: [String] = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    /// Strict HTTPS host allowlist used for both initial URLs and HTTP redirects.
    public static func isAllowedDownloadURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return allowedHostSuffixes.contains { allowed in
            host == allowed || host.hasSuffix(".\(allowed)")
        }
    }

    /// Decodes a GitHub `/releases/latest` JSON payload and selects the architecture-matching `.zip` + optional `SHA256SUMS.txt`.
    public static func parseLatestRelease(
        from data: Data,
        preferredArch: String = "arm64"
    ) throws -> GitHubReleaseInfo {
        struct RawAsset: Decodable {
            let name: String
            let size: Int64
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case size
                case browserDownloadURL = "browser_download_url"
            }
        }

        struct RawRelease: Decodable {
            let tagName: String
            let name: String?
            let body: String?
            let draft: Bool
            let prerelease: Bool
            let htmlURL: String
            let publishedAt: String?
            let assets: [RawAsset]

            enum CodingKeys: String, CodingKey {
                case tagName = "tag_name"
                case name
                case body
                case draft
                case prerelease
                case htmlURL = "html_url"
                case publishedAt = "published_at"
                case assets
            }
        }

        let raw: RawRelease
        do {
            raw = try JSONDecoder().decode(RawRelease.self, from: data)
        } catch {
            throw GitHubUpdateParserError.invalidJSON
        }

        guard !raw.draft, !raw.prerelease else {
            throw GitHubUpdateParserError.draftOrPrereleaseSkipped
        }

        guard let version = SemanticVersion(parsing: raw.tagName) else {
            throw GitHubUpdateParserError.invalidVersionTag(raw.tagName)
        }

        guard let htmlURL = URL(string: raw.htmlURL), isAllowedDownloadURL(htmlURL) else {
            throw GitHubUpdateParserError.untrustedDownloadURL(raw.htmlURL)
        }

        // Prefer architecture-specific HoldV ZIP (e.g. HoldV-1.1.2-arm64.zip), fallback to universal HoldV-*.zip
        let archToken = preferredArch.lowercased()
        let zipCandidates = raw.assets.filter { asset in
            let lower = asset.name.lowercased()
            return lower.hasSuffix(".zip") && !lower.contains("notary") && !lower.contains("dsym")
        }

        let selectedZip = zipCandidates.first(where: { $0.name.lowercased().contains(archToken) })
            ?? zipCandidates.first(where: { $0.name.lowercased().contains("universal") })
            ?? zipCandidates.first

        guard let selectedZip else {
            throw GitHubUpdateParserError.missingDownloadAsset
        }

        guard let zipURL = URL(string: selectedZip.browserDownloadURL), isAllowedDownloadURL(zipURL) else {
            throw GitHubUpdateParserError.untrustedDownloadURL(selectedZip.browserDownloadURL)
        }

        var checksumURL: URL?
        if let checksumAsset = raw.assets.first(where: {
            let lower = $0.name.lowercased()
            return lower == "sha256sums.txt" || lower == "sha256sums"
        }) {
            guard let parsed = URL(string: checksumAsset.browserDownloadURL), isAllowedDownloadURL(parsed) else {
                throw GitHubUpdateParserError.untrustedDownloadURL(checksumAsset.browserDownloadURL)
            }
            checksumURL = parsed
        }

        let publishedDate: Date? = raw.publishedAt.flatMap { iso in
            let formatter = ISO8601DateFormatter()
            return formatter.date(from: iso)
        }

        let cleanTitle = (raw.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "HoldV v\(version.normalizedString)"
        let cleanBody = raw.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return GitHubReleaseInfo(
            version: version,
            tagName: raw.tagName,
            title: cleanTitle,
            releaseNotes: cleanBody,
            htmlURL: htmlURL,
            zipAssetURL: zipURL,
            zipAssetName: selectedZip.name,
            zipAssetSize: selectedZip.size,
            checksumAssetURL: checksumURL,
            publishedAt: publishedDate
        )
    }

    /// Parses standard `shasum -a 256` output (`<64-hex>  <filename>`) and returns the lowercased digest for `filename`.
    public static func parseExpectedSHA256(from checksumsText: String, forFilename filename: String) -> String? {
        let targetName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else { return nil }

        for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count >= 66 else { continue }

            // First token is 64-char hex digest
            guard let firstSpace = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let digest = String(line[..<firstSpace]).lowercased()
            guard digest.count == 64, digest.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }) else {
                continue
            }

            var fileToken = String(line[firstSpace...]).trimmingCharacters(in: .whitespaces)
            if fileToken.hasPrefix("*") {
                fileToken.removeFirst()
            }
            let baseName = URL(fileURLWithPath: fileToken).lastPathComponent
            if fileToken == targetName || baseName == targetName {
                return digest
            }
        }
        return nil
    }
}

/// Pure cadence & skip policy for automatic and manual update checks.
public enum UpdateCheckPolicy {
    public static let defaultAutoCheckInterval: TimeInterval = 86_400 // 24 hours

    public static func shouldAutoCheck(
        enabled: Bool,
        lastCheckAt: Date?,
        now: Date = Date(),
        interval: TimeInterval = defaultAutoCheckInterval
    ) -> Bool {
        guard enabled else { return false }
        guard let lastCheckAt else { return true }
        return now.timeIntervalSince(lastCheckAt) >= interval
    }

    public static func shouldOfferUpdate(
        releaseVersion: SemanticVersion,
        currentVersion: SemanticVersion,
        skippedVersion: String?,
        ignoreSkipped: Bool
    ) -> Bool {
        guard releaseVersion > currentVersion else { return false }
        if !ignoreSkipped,
           let skipped = skippedVersion.flatMap(SemanticVersion.init(parsing:)),
           skipped == releaseVersion {
            return false
        }
        return true
    }
}
