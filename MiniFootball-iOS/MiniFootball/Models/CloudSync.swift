import Foundation

/// Saves small JSON blobs to UserDefaults and mirrors them to the user's
/// private iCloud key-value store, so settings and stats follow them to a new
/// device. The app stays fully offline: iCloud syncs in the background when
/// it is available, and nothing breaks when it is not.
///
/// Conflicts are resolved last-write-wins using a timestamp stored next to
/// each blob.
@MainActor
final class CloudSync {
    static let shared = CloudSync()

    private let local = UserDefaults.standard
    private let cloud = NSUbiquitousKeyValueStore.default
    private var handlers: [String: (Data) -> Void] = [:]

    private init() {
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: cloud, queue: .main) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            MainActor.assumeIsolated { self?.cloudChanged(keys) }
        }
        cloud.synchronize()
    }

    /// True when the device is signed in to iCloud.
    var isAvailable: Bool { FileManager.default.ubiquityIdentityToken != nil }

    private func stampKey(_ key: String) -> String { key + ".modified" }

    /// The newest copy of a blob, from this device or from iCloud.
    func load(_ key: String) -> Data? {
        let localStamp = local.double(forKey: stampKey(key))
        let cloudStamp = cloud.double(forKey: stampKey(key))
        if let cloudData = cloud.data(forKey: key), cloudStamp > localStamp {
            local.set(cloudData, forKey: key)
            local.set(cloudStamp, forKey: stampKey(key))
            return cloudData
        }
        let localData = local.data(forKey: key)
        // First launch with iCloud (or data saved before sync existed): upload it.
        if let localData, cloud.data(forKey: key) == nil {
            let stamp = localStamp > 0 ? localStamp : Date().timeIntervalSince1970
            local.set(stamp, forKey: stampKey(key))
            cloud.set(localData, forKey: key)
            cloud.set(stamp, forKey: stampKey(key))
        }
        return localData
    }

    func save(_ data: Data, key: String) {
        let stamp = Date().timeIntervalSince1970
        local.set(data, forKey: key)
        local.set(stamp, forKey: stampKey(key))
        cloud.set(data, forKey: key)
        cloud.set(stamp, forKey: stampKey(key))
    }

    /// Calls `handler` on the main actor when a newer copy arrives from another device.
    func observe(_ key: String, handler: @escaping (Data) -> Void) {
        handlers[key] = handler
    }

    private func cloudChanged(_ keys: [String]) {
        for (key, handler) in handlers where keys.contains(key) || keys.contains(stampKey(key)) {
            let cloudStamp = cloud.double(forKey: stampKey(key))
            guard cloudStamp > local.double(forKey: stampKey(key)), let data = cloud.data(forKey: key) else { continue }
            local.set(data, forKey: key)
            local.set(cloudStamp, forKey: stampKey(key))
            handler(data)
        }
    }
}
