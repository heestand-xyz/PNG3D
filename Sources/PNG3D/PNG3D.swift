import Foundation
import AsyncGraphics
import TextureMap

public struct PNG3D {
    
    public static let fileExtension: String = "png3d"
    
    private static let folderName: String = fileExtension
    private static let fileName: String = "image"
    private static let infoName: String = "info"
    private static let layersName: String = "layers"
    private static let layerName: String = "layer"
    
    public enum PNG3DError: LocalizedError, CustomLocalizedStringResourceConvertible {
        case noFolderFound
        case noInfoFileFound
        case noLayersFolderFound
        case noLayerFileFound(index: Int)
        case invalidArchive
        case unsafeArchivePath
        case invalidResolution

        public var errorDescription: String? {
            String(localized: localizedStringResource)
        }

        public var localizedStringResource: LocalizedStringResource {
            let catalog: LocalizedStringResource.BundleDescription = .atURL(Bundle.module.bundleURL)
            return switch self {
            case .noFolderFound:
                .init("error.png3d.noFolderFound", defaultValue: "The PNG3D folder was not found.", bundle: catalog)
            case .noInfoFileFound:
                .init("error.png3d.noInfoFileFound", defaultValue: "The PNG3D info file was not found.", bundle: catalog)
            case .noLayersFolderFound:
                .init("error.png3d.noLayersFolderFound", defaultValue: "The PNG3D layers folder was not found.", bundle: catalog)
            case .noLayerFileFound(let index):
                .init("error.png3d.noLayerFileFound", defaultValue: "The PNG3D layer file at index \(String(index)) was not found.", bundle: catalog)
            case .invalidArchive:
                .init("error.png3d.invalidArchive", defaultValue: "The PNG3D archive is invalid.", bundle: catalog)
            case .unsafeArchivePath:
                .init("error.png3d.unsafeArchivePath", defaultValue: "The PNG3D archive contains an unsafe path.", bundle: catalog)
            case .invalidResolution:
                .init("error.png3d.invalidResolution", defaultValue: "The PNG3D resolution must be positive in every dimension.", bundle: catalog)
            }
        }
    }
    
    public static func read(data: Data) async throws -> Graphic3D {
        
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("png3d_read_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempURL, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        
        let url = tempURL.appendingPathComponent("temp.\(Self.fileExtension)")
        
        try data.write(to: url)
        
        return try await read(url: url)
    }
    
    public static func read(url: URL) async throws -> Graphic3D {
        
        try await withUnzippedArchive(at: url) { contentsURL in
            try await readContents(at: contentsURL)
        }
    }

    private static func readContents(at contentsURL: URL) async throws -> Graphic3D {
        let folderURL = contentsURL.appendingPathComponent(Self.folderName)
        guard FileManager.default.fileExists(atPath: folderURL.path) else {
            throw PNG3DError.noFolderFound
        }
        
        /// Info
        
        let infoFileURL = folderURL.appendingPathComponent(Self.infoName, conformingTo: .json)
        guard FileManager.default.fileExists(atPath: infoFileURL.path) else {
            throw PNG3DError.noInfoFileFound
        }
        
        let decoder = JSONDecoder()
        
        let infoData: Data = try Data(contentsOf: infoFileURL)
        let info: PNG3DInfo = try decoder.decode(PNG3DInfo.self, from: infoData)
        let resolution: PNG3DResolution = info.resolution
        guard resolution.width > 0, resolution.height > 0, resolution.depth > 0 else {
            throw PNG3DError.invalidResolution
        }
        
        /// Layers
        
        let layersFolderURL = folderURL
            .appendingPathComponent(Self.layersName)
        guard FileManager.default.fileExists(atPath: layersFolderURL.path) else {
            throw PNG3DError.noLayersFolderFound
        }
        
        /// Graphics
        
        var graphics: [Graphic] = []
        for index in 0..<resolution.depth {
            let layerFileURL = layersFolderURL.appendingPathComponent("\(Self.layerName)_\(index)", conformingTo: .png)
            guard FileManager.default.fileExists(atPath: layerFileURL.path) else {
                throw PNG3DError.noLayerFileFound(index: index)
            }
            let graphic: Graphic = try await .image(url: layerFileURL)
            graphics.append(graphic)
        }
        
        /// Graphic 3D
        
        return try await .construct(graphics: graphics)
    }
    
    public static func write(graphic3D: Graphic3D) async throws -> Data {
        let url: URL = try await write(graphic3D: graphic3D)
        let data = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        return data
    }
    
    public static func write(graphic3D: Graphic3D) async throws -> URL {
        
        /// Graphics
        
        let graphics: [Graphic] = try await graphic3D.samples()
        
        /// Images
        
        let images: [Data] = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            
            for (index, layer) in graphics.enumerated() {
                group.addTask {
                    let image: Data = try await layer.pngData
                    return (index, image)
                }
            }
            
            var images: [Int: Data] = [:]
            for try await (index, image) in group {
                images[index] = image
            }
            
            return Array(images)
                .sorted(by: { $0.key < $1.key })
                .map(\.value)
        }
        
        let tempID = UUID()
        
        /// File
        
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("png3d_write_\(tempID.uuidString)")
        try FileManager.default.createDirectory(at: tempURL, withIntermediateDirectories: false)
        
        let folderURL = tempURL
            .appendingPathComponent(Self.folderName)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
        
        /// Info
        
        let resolution = PNG3DResolution(width: Int(graphic3D.width),
                                         height: Int(graphic3D.height),
                                         depth: Int(graphic3D.depth))
        let info = PNG3DInfo(resolution: resolution)
        
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let infoData = try encoder.encode(info)
        
        let infoFileURL = folderURL.appendingPathComponent(Self.infoName, conformingTo: .json)
        try infoData.write(to: infoFileURL)
        
        /// Layers
        
        let layersFolderURL = folderURL
            .appendingPathComponent(Self.layersName)
        try FileManager.default.createDirectory(at: layersFolderURL, withIntermediateDirectories: false)
        
        try await withThrowingTaskGroup(of: Void.self) { group in
            
            for (index, image) in images.enumerated() {
                let layerFileURL = layersFolderURL.appendingPathComponent("\(Self.layerName)_\(index)", conformingTo: .png)
                group.addTask {
                    try image.write(to: layerFileURL)
                }
            }
            
            try await group.waitForAll()
        }
        
        let zipURL: URL = try await zip(folderURL, as: "\(Self.fileName)_\(tempID.uuidString)")

        try FileManager.default.removeItem(at: tempURL)

        let png3dURL: URL = zipURL
            .deletingPathExtension()
            .appendingPathExtension(Self.fileExtension)
        try FileManager.default.moveItem(at: zipURL, to: png3dURL)
        
        return png3dURL
    }
}
