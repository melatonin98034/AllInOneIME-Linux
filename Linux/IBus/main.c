/* The Linux shell's process, the counterpart of the Mac shell's main.swift: start the shell (its platform), then
 * stand up an IBus factory that makes an AioimeEngine (engine.c) for each field that asks. IBus starts this
 * process itself (the component XML's exec line carries --ibus) once the component is registered; run by hand
 * without --ibus it registers its component from the XML next to the binary, for development. */
#include <ibus.h>
#include <stdlib.h>
#include <string.h>

#include "aioime_bridge.h"

GType aioime_engine_get_type(void);

static void on_disconnected(IBusBus *bus, gpointer data) {
    (void)bus;
    (void)data;
    aioime_shell_stop(); /* the question sessions' processes end with the engine */
    ibus_quit();
}

int main(int argc, char **argv) {
    gboolean by_daemon = FALSE;
    for (int index = 1; index < argc; index++)
        if (strcmp(argv[index], "--ibus") == 0)
            by_daemon = TRUE;

    aioime_shell_start();

    ibus_init();
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) {
        g_warning("AllInOneIME: not connected to the IBus daemon");
        return 1;
    }
    g_signal_connect(bus, "disconnected", G_CALLBACK(on_disconnected), NULL);

    IBusFactory *factory = ibus_factory_new(ibus_bus_get_connection(bus));
    ibus_factory_add_engine(factory, "allinoneime", aioime_engine_get_type());

    if (by_daemon) {
        ibus_bus_request_name(bus, "org.allinoneime.IBus.AllInOneIME", 0);
    } else {
        /* Development: register the component from the XML installed beside the binary (the Makefile puts it
         * there), so the daemon can start this process on demand like the installed one. */
        gchar *directory = g_path_get_dirname(argv[0]);
        gchar *path = g_build_filename(directory, "allinoneime.xml", NULL);
        IBusComponent *component = ibus_component_new_from_file(path);
        if (component)
            ibus_bus_register_component(bus, component);
        else
            g_warning("AllInOneIME: no component at %s; run under the daemon that started us", path);
        g_free(path);
        g_free(directory);
    }

    ibus_main();
    return 0;
}
