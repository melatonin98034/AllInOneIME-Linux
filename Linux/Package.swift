// swift-tools-version: 6.0
import PackageDescription

// The Linux shell: an IBus engine in front of the core, laid out as the macOS shell is (the root package): a library
// with what only Linux has (`Platform.linux`, the session services) and a thin executable the framework starts. What
// every platform shares is the core, ../Core (a package of its own), as in the root package.
//
// The IBus glue itself is C (an IBusEngine is a GObject subclass; Swift cannot define one) and lives in IBus/, built
// by IBus/Makefile against this package's library product: the C side is a few hundred lines that forward key events
// and focus changes to the Swift bridge exported from AllInOneIMELinux (IBusBridgeC.swift), and do what the bridge
// answers (commit, preedit, the candidate table) through the callbacks it registers there.

/// The core's package, as the root package names it.
let corePackage = "core"
func core(_ product: String) -> Target.Dependency { .product(name: product, package: corePackage) }

let package = Package(
    name: "AllInOneIMELinux",
    platforms: [.macOS(.v14)],  // the core's floor; this package is only ever built on Linux
    products: [
        .library(name: "AllInOneIMELinux", targets: ["AllInOneIMELinux"]),
        // The settings entry point until the shell has a settings window: writes the same config.json through
        // the core's own calls, and keeps API keys in the platform's secret store.
        .executable(name: "allinoneime-config", targets: ["AllInOneIMEConfig"]),
    ],
    dependencies: [.package(path: "../Core")],
    targets: [
        // librime's C API (its headers, from the official 1.16.1 release, in include/), as the core package's
        // `CRime` is the Mac's and Windows' shells': the library is the system's to link (built from the same
        // release's source into /usr/local/lib, where its `rime.pc` points; the IBus Makefile adds it to the
        // engine's link too).
        .systemLibrary(name: "CRimeLinux", pkgConfig: "rime"),

        // libsecret's C API (the Secret Service's client library), as `CRimeLinux` is librime's: the library
        // is the system's to link (the libsecret-1 package, where its `libsecret-1.pc` points).
        .systemLibrary(name: "CLibSecret", pkgConfig: "libsecret-1"),

        // The secret store's calls, in C: libsecret's entry points are variadic, which Swift cannot call, so
        // this thin layer gives them fixed signatures for `SecretServiceStore.swift`.
        .target(name: "CSecretService", dependencies: ["CLibSecret"]),

        // GIO's C API (the session bus), as `CLibSecret` is libsecret's: the library is the
        // system's to link (the libglib2.0 package, where its `gio-2.0.pc` points).
        .systemLibrary(name: "CGio", pkgConfig: "gio-2.0"),

        // The desktop notification's call, in C: one synchronous D-Bus call to the session's
        // notification server behind a fixed signature, for `LinuxDesktopNotification.swift` —
        // the title and body travel as D-Bus parameters, never in a process's argv.
        .target(name: "CNotify", dependencies: ["CGio"]),

        // The Linux shell's library: `Platform.linux`, `SessionServices.linux`, the IBus key mapping, the per-field
        // session bridge (the InputController's counterpart) and the C ABI the IBus engine in IBus/ calls.
        .target(name: "AllInOneIMELinux",
                dependencies: [core("AllInOneIMECore"), "CRimeLinux", "CSecretService", "CNotify"]),

        .executableTarget(name: "AllInOneIMEConfig", dependencies: ["AllInOneIMELinux", core("AllInOneIMECore")]),

        // The shell's tests: the bridge driven headless (no IBus, no desktop), as the core's tests drive a session
        // through FakeHost.
        .testTarget(name: "AllInOneIMELinuxTests", dependencies: ["AllInOneIMELinux", core("AllInOneIMECore")]),
    ]
)
