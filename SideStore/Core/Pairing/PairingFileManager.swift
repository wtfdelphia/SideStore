//
//  PairingFileManager.swift
//  SideStore
//
//  Created by Magesh K on 17/06/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import UniformTypeIdentifiers
import MinimuxerCommon

public struct PairingFileMetadata: Sendable {
    public let exists: Bool
    public let size: Int64
    public let creationDate: Date?
    public let modificationDate: Date?
}

final class PairingFileManager: NSObject {
    static let shared = PairingFileManager()

    static var supportedContentTypes: [UTType] {
        var types = AppConstants.Pairing.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        types.append(contentsOf: [.propertyList, .xml])
        return types
    }

    var activeProtocol: PairingProtocol {
        minimuxerPairingProtocol()
    }

    var persistedActiveProtocol: PairingProtocol? {
        get { UserDefaults.standard.activePairingProtocol }
        set { UserDefaults.standard.activePairingProtocol = newValue }
    }

    var preferredProtocol: PairingProtocol? {
        get { UserDefaults.standard.preferredPairingProtocol }
        set { UserDefaults.standard.preferredPairingProtocol = newValue }
    }

    nonisolated func pairingFileURL(for mode: PairingProtocol) -> URL {
        let fileName = mode == .rppairing ? AppConstants.Pairing.remotePairingFileName : AppConstants.Pairing.lockdownPairingFileName
        return FileManager.default.documentsDirectory.appendingPathComponent(fileName)
    }

    /// Protocol used when the user has not expressed a preference.
    /// Mirrors the rule in `migratePairingFilesIfNeeded()`.
    var defaultProtocol: PairingProtocol {
        if #available(iOS 17.4, *) {
            return .rppairing
        }
        return .lockdown
    }

    /// Adoption fallback (dev-local): pairing file(s) exist on disk but no
    /// protocol was ever recorded (e.g. placed externally, or state lost
    /// after a successful import). Records the protocol of the file that
    /// actually exists as the persisted active protocol. Never touches
    /// `preferredProtocol`, and never resurrects files after a reset.
    /// Note: this makes `hasPairingFile()` write to UserDefaults.
    @discardableResult
    func adoptOnDiskPairingFileIfNeeded() -> PairingProtocol? {
        guard !UserDefaults.standard.isPairingReset,
              preferredProtocol == nil,
              persistedActiveProtocol == nil else {
            return nil
        }
        let hasRemote = hasPairingFile(for: .rppairing)
        let hasLockdown = hasPairingFile(for: .lockdown)
        let adopted: PairingProtocol?
        if hasRemote && hasLockdown {
            adopted = defaultProtocol
        } else if hasRemote {
            adopted = .rppairing
        } else if hasLockdown {
            adopted = .lockdown
        } else {
            adopted = nil
        }
        if let adopted {
            persistedActiveProtocol = adopted
            debugLog("[PairingFile] Adopted on-disk \(adopted.rawValue) pairing file (no protocol was recorded).")
        }
        return adopted
    }

    nonisolated func hasPairingFile(for mode: PairingProtocol) -> Bool {
        return FileManager.default.fileExists(atPath: pairingFileURL(for: mode).path)
    }

    nonisolated func hasPairingFile() -> Bool {
        guard !UserDefaults.standard.isPairingReset else { return false }
        adoptOnDiskPairingFileIfNeeded()
        if let target = preferredProtocol, hasPairingFile(for: target) {
            return true
        }
        if let mode = persistedActiveProtocol, hasPairingFile(for: mode) {
            return true
        }
        return false
    }

    nonisolated func metadata(for mode: PairingProtocol) -> PairingFileMetadata {
        let fileURL = pairingFileURL(for: mode)
        let path = fileURL.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            return PairingFileMetadata(exists: false, size: 0, creationDate: nil, modificationDate: nil)
        }
        let attrs = (try? fm.attributesOfItem(atPath: path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let creation = (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date)
        let mod = attrs[.modificationDate] as? Date
        return PairingFileMetadata(exists: true, size: size, creationDate: creation, modificationDate: mod)
    }

    nonisolated func fetchPairingFile(for mode: PairingProtocol) -> String? {
        let fileURL = pairingFileURL(for: mode)
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path),
           let contents = try? String(contentsOf: fileURL), !contents.isEmpty 
        {
            return contents
        }
        return nil
    }

    nonisolated func fetchPairingFile(preferred: PairingProtocol? = nil) -> String? {
        guard !UserDefaults.standard.isPairingReset else { return nil }
        if preferred == nil {
            adoptOnDiskPairingFileIfNeeded()
        }
        let targetPreferred = preferred ?? preferredProtocol
        if let targetPreferred, let contents = fetchPairingFile(for: targetPreferred) {
            return contents
        }
        if let persisted = persistedActiveProtocol {
            return fetchPairingFile(for: persisted)
        }
        return nil
    }
    
    nonisolated func migratePairingFilesIfNeeded() {
        let fileManager = FileManager.default
        let lockdownURL = fileManager.documentsDirectory.appendingPathComponent(AppConstants.Pairing.lockdownPairingFileName)
        let remoteURL = fileManager.documentsDirectory.appendingPathComponent(AppConstants.Pairing.remotePairingFileName)

        let legacyURL = fileManager.documentsDirectory.appendingPathComponent(AppConstants.Pairing.legacyPairingFileName)
        guard fileManager.fileExists(atPath: legacyURL.path),
              let content = try? String(contentsOf: legacyURL), !content.isEmpty else 
        { 
            return 
        }

        let remoteRP = try? PairingFileManager.shared.parse(content: content, preferred: .rppairing)
        let lockdown = try? PairingFileManager.shared.parse(content: content, preferred: .lockdown)
        if let remoteRP {
            let remoteContent = remoteRP.rawContent
            try? remoteContent.write(to: remoteURL, atomically: true, encoding: .utf8)
            debugLog("[PairingFileManager] Migrated remote pairing file to '\(remoteURL.path)'.")
        }
        if let lockdown {
            let lockdownContent = lockdown.rawContent
            try? lockdownContent.write(to: lockdownURL, atomically: true, encoding: .utf8)
            debugLog("[PairingFileManager] Migrated lockdown pairing file to '\(lockdownURL.path)'.")
        }
        
        
        if #available(iOS 17.4, *), remoteRP != nil {
            Self.shared.persistedActiveProtocol = .rppairing
        } else if lockdown != nil {
            Self.shared.persistedActiveProtocol = .lockdown
        } else {
            debugLog("[PairingFileManager] The pairing file is either invalid or corrupted.")
            return
        }
        
        try? fileManager.removeItem(at: legacyURL)
        debugLog("[PairingFileManager] Removed legacy pairing file '\(legacyURL.path)'.")
        
        UserDefaults.standard.isPairingReset = false
    }
    
    @discardableResult
    nonisolated func parse(content: String, preferred: PairingProtocol? = nil) throws -> any PairingFile {
        try PairingFileParser.parse(content: content, preferred: preferred)
    }

    @discardableResult
    func savePairingFile(contents: String, preferred: PairingProtocol? = nil) throws -> any PairingFile {
        let parsed = try parse(content: contents, preferred: preferred)
        let destinationURL = pairingFileURL(for: parsed.mode)
        // Persist only the filtered single-protocol content, so a file
        // saved here can never fail a later preferred=nil parse as ambiguous.
        try parsed.rawContent.write(to: destinationURL, atomically: true, encoding: .utf8)
        debugLog("[PairingFile] Saved \(parsed.mode.rawValue) pairing file to: \(destinationURL.path)")
        UserDefaults.standard.isPairingReset = false
        return parsed
    }

    /// Protocols whose credentials are complete in `content`.
    func availableProtocols(in content: String) -> [PairingProtocol] {
        [PairingProtocol.rppairing, .lockdown].filter {
            (try? parse(content: content, preferred: $0)) != nil
        }
    }

    /// Split-save (dev-local): accepts single- and dual-protocol pairing
    /// files (e.g. iloader exports, which carry both Remote Pairing and
    /// Lockdown credentials). Every complete protocol in the file is saved
    /// as its own filtered single-protocol file. Parsing happens fully in
    /// memory before anything is written, and protocol records are only
    /// updated after all writes succeed.
    ///
    /// - Parameter preferred: explicit protocol chosen by the caller. When
    ///   given, it must be present in the file, and both
    ///   `preferredProtocol` and `persistedActiveProtocol` are updated to
    ///   it. When nil, `preferredProtocol` is left untouched and the
    ///   persisted active protocol becomes the system default among the
    ///   protocols present in the file.
    /// - Returns: the parsed file for the resulting active protocol.
    @discardableResult
    func saveSplitPairingFile(contents: String, preferred: PairingProtocol? = nil) throws -> any PairingFile {
        let parsedByMode: [PairingProtocol: any PairingFile] = [
            .rppairing: try? parse(content: contents, preferred: .rppairing),
            .lockdown: try? parse(content: contents, preferred: .lockdown)
        ].compactMapValues { $0 }

        guard !parsedByMode.isEmpty else {
            // Neither protocol is complete: rethrow the original
            // preferred=nil error so the message lists both sides' gaps.
            return try parse(content: contents, preferred: nil)
        }

        let activeMode: PairingProtocol
        if let preferred {
            guard parsedByMode[preferred] != nil else {
                // Caller asked for a protocol this file does not contain:
                // surface that protocol's incomplete-credentials error.
                return try parse(content: contents, preferred: preferred)
            }
            activeMode = preferred
        } else if parsedByMode[defaultProtocol] != nil {
            activeMode = defaultProtocol
        } else {
            activeMode = parsedByMode.keys.first!
        }

        for (mode, parsed) in parsedByMode {
            let destinationURL = pairingFileURL(for: mode)
            try parsed.rawContent.write(to: destinationURL, atomically: true, encoding: .utf8)
            debugLog("[PairingFile] Saved \(mode.rawValue) pairing file to: \(destinationURL.path)")
        }

        persistedActiveProtocol = activeMode
        if let preferred {
            preferredProtocol = preferred
        }
        UserDefaults.standard.isPairingReset = false
        return parsedByMode[activeMode]!
    }

    func readPairingFileContent(from url: URL) throws -> String {
        let isSecured = url.startAccessingSecurityScopedResource()
        defer {
            if isSecured {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        guard let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return content
    }

    func inspectPairingFile(from url: URL, preferred: PairingProtocol? = nil) throws -> (content: String, file: any PairingFile) {
        let content = try readPairingFileContent(from: url)
        let parsed = try parse(content: content, preferred: preferred)
        return (content, parsed)
    }

    func importPairingFile(from url: URL, preferred: PairingProtocol? = nil) throws {
        let content = try readPairingFileContent(from: url)
        try saveSplitPairingFile(contents: content, preferred: preferred)
    }

    func deletePairingFile(for mode: PairingProtocol) {
        let fileURL = pairingFileURL(for: mode)
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.removeItem(at: fileURL)
            debugLog("[PairingFile] Deleted \(mode.rawValue) pairing file: \(fileURL.path)")
        }
        if mode == persistedActiveProtocol {
            persistedActiveProtocol = nil
        }
    }

    func resetAllPairingFiles() {
        let fm = FileManager.default
        let files = [
            AppConstants.Pairing.lockdownPairingFileName,
            AppConstants.Pairing.remotePairingFileName,
            AppConstants.Pairing.legacyPairingFileName
        ]
        for name in files {
            let path = fm.documentsDirectory.appendingPathComponent(name)
            if fm.fileExists(atPath: path.path) {
                try? fm.removeItem(at: path)
            }
        }
        UserDefaults.standard.isPairingReset = true
        persistedActiveProtocol = nil
        debugLog("[PairingFile] Reset all pairing files.")
    }
}
