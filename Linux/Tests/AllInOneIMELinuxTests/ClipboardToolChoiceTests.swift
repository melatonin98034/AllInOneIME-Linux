import Testing
@testable import AllInOneIMELinux

/// GNOME's compositor has no data-control protocol, so wl-copy and wl-paste take focus to reach
/// its clipboard: there the X11 tools (XWayland) go first, and the history poll never falls back to wl-paste.
struct ClipboardToolChoiceTests {
    // /bin/true stands in for an installed tool; a missing path is filtered out.
    let wayland = [LinuxClipboard.Tool(path: "/bin/true", arguments: ["wl"])]
    let x11 = [LinuxClipboard.Tool(path: "/bin/true", arguments: ["x11"])]

    @Test func gnomeWaylandPutsXWaylandFirst() {
        let environment = ["WAYLAND_DISPLAY": "wayland-0", "DISPLAY": ":0",
                           "XDG_CURRENT_DESKTOP": "ubuntu:GNOME"]
        #expect(LinuxClipboard.tools(wayland: wayland, x11: x11, environment: environment)
                .map(\.arguments) == [["x11"], ["wl"]])
        #expect(LinuxClipboard.tools(wayland: wayland, waylandFallback: false, x11: x11,
                                     environment: environment)
                .map(\.arguments) == [["x11"]])
    }

    @Test func gnomeWaylandWithoutXWaylandReadsNothing() {
        let environment = ["WAYLAND_DISPLAY": "wayland-0", "XDG_CURRENT_DESKTOP": "GNOME"]
        #expect(LinuxClipboard.tools(wayland: wayland, waylandFallback: false, x11: x11,
                                     environment: environment).isEmpty)
        // A write the user asked for still has wl-copy.
        #expect(LinuxClipboard.tools(wayland: wayland, x11: x11, environment: environment)
                .map(\.arguments) == [["wl"]])
    }

    @Test func otherWaylandDesktopsKeepWaylandFirst() {
        for desktop in ["KDE", "sway", "Hyprland", ""] {
            let environment = ["WAYLAND_DISPLAY": "wayland-1", "DISPLAY": ":0",
                               "XDG_CURRENT_DESKTOP": desktop]
            #expect(LinuxClipboard.tools(wayland: wayland, waylandFallback: false, x11: x11,
                                         environment: environment)
                    .map(\.arguments) == [["wl"], ["x11"]])
        }
    }

    @Test func gnomeOnX11IsUnchanged() {
        let environment = ["DISPLAY": ":0", "XDG_CURRENT_DESKTOP": "GNOME"]
        #expect(LinuxClipboard.tools(wayland: wayland, waylandFallback: false, x11: x11,
                                     environment: environment)
                .map(\.arguments) == [["x11"]])
    }

    @Test func gnomeIsRecognisedUnderItsSessionNames() {
        for desktop in ["GNOME", "ubuntu:GNOME", "GNOME-Classic:GNOME", "gnome", "Pop:GNOME"] {
            #expect(LinuxClipboard.focusTakingWaylandTools(["XDG_CURRENT_DESKTOP": desktop]))
        }
        for desktop in ["KDE", "sway", "XFCE", "Unity", ""] {
            #expect(!LinuxClipboard.focusTakingWaylandTools(["XDG_CURRENT_DESKTOP": desktop]))
        }
    }
}
