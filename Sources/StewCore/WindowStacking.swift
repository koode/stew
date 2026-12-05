/// Where stew's own windows stand among all the windows on screen. Activating stew, which
/// the reply field needs for the keyboard, brings every stew window to the front, so a
/// Settings window that sat behind other apps' windows would stay in front of them. Each
/// window is put back behind the window that was in front of it before.
public enum WindowStacking {
    /// For each of `own` (window numbers) that had a window in front of it, the number of
    /// that window. `frontToBack` lists the window numbers on screen, frontmost first. A
    /// window that was frontmost, or is not on screen, has nothing to go back behind.
    public static func windowsInFront(of own: [Int], frontToBack: [Int]) -> [(window: Int, behind: Int)] {
        frontToBack.indices.dropFirst().compactMap { index in
            let window = frontToBack[index]
            return own.contains(window) ? (window: window, behind: frontToBack[index - 1]) : nil
        }
    }
}
