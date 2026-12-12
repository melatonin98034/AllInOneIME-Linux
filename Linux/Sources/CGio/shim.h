// GIO's C API (the session bus and the desktop's services on it), as `CLibSecret` is libsecret's:
// the library itself is the system's to provide (the libglib2.0 package; `pkgConfig: "gio-2.0"`
// names where it lives). Only `CNotify` includes it, for the one call it wraps.
#include <gio/gio.h>
