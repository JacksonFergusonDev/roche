import Darwin

/// Never make a cloud provider download placeholder files or folders: reading one would fetch it over the network,
/// and a stalled provider would block the thread for good. With materialization off, reading a placeholder fails at
/// once instead. The policy is per thread, so put it back before anything that can suspend.
enum DatalessFiles {
    /// Returns the policy to pass to `restore`.
    static func stopMaterializing() -> Int32 {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        return previous
    }

    static func restore(_ previous: Int32) {
        guard previous >= 0 else { return }
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous)
    }
}
