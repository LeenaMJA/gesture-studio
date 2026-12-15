import Foundation

enum StudioDemo {
    static let title = "Windowlight"

    static func song(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "Demo Song", withExtension: "wav")
    }

    static func lead(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "Demo Lead", withExtension: "wav")
    }

    static func backing(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "Demo Backing", withExtension: "wav")
    }
}
