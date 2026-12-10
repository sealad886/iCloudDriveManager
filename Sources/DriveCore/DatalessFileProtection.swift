import Darwin

public enum DatalessFileProtection {
    /// Keep cloud placeholders dataless throughout each app and helper process.
    public static func enableForProcess() -> Bool {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_PROCESS
        let disabled = IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        if getiopolicy_np(type, scope) == disabled { return true }
        return setiopolicy_np(type, scope, disabled) == 0 && getiopolicy_np(type, scope) == disabled
    }
}
