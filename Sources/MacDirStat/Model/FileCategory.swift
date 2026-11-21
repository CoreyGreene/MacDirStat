import SwiftUI

/// Groups file extensions into colored categories for the treemap and legend.
enum FileCategory: String, CaseIterable, Identifiable {
    case video, audio, image, code, archive, document, application, data, other, folder

    var id: String { rawValue }

    /// Categories shown in the legend (folders aren't colored blocks).
    static let legend: [FileCategory] = [.video, .audio, .image, .code, .archive, .document, .application, .data, .other]

    var label: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .image: "Images"
        case .code: "Code & text"
        case .archive: "Archives & disk images"
        case .document: "Documents"
        case .application: "Apps & binaries"
        case .data: "Data & models"
        case .other: "Other"
        case .folder: "Folder"
        }
    }

    var color: Color {
        switch self {
        case .video: Color(red: 0.90, green: 0.32, blue: 0.32)
        case .audio: Color(red: 0.66, green: 0.42, blue: 0.92)
        case .image: Color(red: 0.96, green: 0.78, blue: 0.26)
        case .code: Color(red: 0.36, green: 0.78, blue: 0.42)
        case .archive: Color(red: 0.96, green: 0.56, blue: 0.22)
        case .document: Color(red: 0.32, green: 0.56, blue: 0.96)
        case .application: Color(red: 0.22, green: 0.76, blue: 0.80)
        case .data: Color(red: 0.92, green: 0.46, blue: 0.72)
        case .other: Color(red: 0.58, green: 0.62, blue: 0.70)
        case .folder: Color(red: 0.45, green: 0.62, blue: 0.88)
        }
    }

    var symbol: String {
        switch self {
        case .video: "film"
        case .audio: "music.note"
        case .image: "photo"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .archive: "archivebox"
        case .document: "doc.text"
        case .application: "app.dashed"
        case .data: "cylinder"
        case .other: "doc"
        case .folder: "folder.fill"
        }
    }

    static func forExtension(_ ext: String) -> FileCategory {
        extensionMap[ext] ?? .other
    }

    private static let extensionMap: [String: FileCategory] = {
        let lists: [(FileCategory, [String])] = [
            (.video, ["mp4", "mov", "m4v", "mkv", "avi", "wmv", "flv", "webm", "mpg", "mpeg", "3gp", "mts", "m2ts", "braw", "r3d"]),
            (.audio, ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "opus", "wma", "caf", "mid", "midi"]),
            (.image, ["jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "tif", "bmp", "webp", "raw", "cr2", "cr3",
                      "nef", "arw", "dng", "psd", "svg", "ico", "icns", "exr", "hdr", "avif"]),
            (.code, ["swift", "c", "h", "m", "mm", "cpp", "hpp", "cc", "py", "js", "mjs", "cjs", "ts", "tsx", "jsx",
                     "java", "kt", "rs", "go", "rb", "php", "cs", "sh", "zsh", "bash", "pl", "lua", "sql", "html",
                     "css", "scss", "json", "yaml", "yml", "toml", "xml", "md", "ipynb", "gradle", "cmake", "map"]),
            (.archive, ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg", "zst", "lz4",
                        "xip", "sparseimage", "img"]),
            (.document, ["pdf", "doc", "docx", "pages", "key", "numbers", "xls", "xlsx", "ppt", "pptx", "txt",
                         "rtf", "epub", "csv", "odt"]),
            (.application, ["app", "dylib", "so", "a", "o", "exe", "dll", "bin", "wasm", "node", "car", "pyc",
                            "class", "jar", "metallib"]),
            (.data, ["db", "sqlite", "sqlite3", "realm", "plist", "log", "dat", "parquet", "npy", "npz", "h5",
                     "pt", "pth", "safetensors", "gguf", "onnx", "ckpt", "pb", "tflite", "mlmodel", "blend",
                     "blend1", "fbx", "obj", "glb", "gltf", "usdz", "vdi", "vmdk", "qcow2", "raw-img", "asar"]),
        ]
        var map: [String: FileCategory] = [:]
        for (category, extensions) in lists {
            for ext in extensions where map[ext] == nil { map[ext] = category }
        }
        return map
    }()
}
