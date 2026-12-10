/* The Linux shell's process, the counterpart of the Mac shell's main.swift: start the shell (its platform), then
 * stand up an IBus factory that makes an AioimeEngine (engine.c) for each field that asks. IBus starts this
 * process itself (the component XML's exec line carries --ibus) once the component is registered; run by hand
 * without --ibus it registers its component from the XML next to the binary, for development. */
#include <ibus.h>
#include <stdlib.h>
#include <string.h>

#include "aioime_bridge.h"

GType aioime_engine_get_type(void);
/* Every live engine taken down (engine.c): a disconnect ends the fields' sessions before the
 * shell stops, instead of quitting under them. */
void aioime_engines_destroy_all(void);

static void on_disconnected(IBusBus *bus, gpointer data) {
    (void)bus;
    (void)data;
    aioime_engines_destroy_all(); /* the fields' sessions end first */
    aioime_shell_stop();          /* the question sessions' processes end with the engine */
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
        aioime_shell_stop();
        g_object_unref(bus);
        return 1;
    }
    g_signal_connect(bus, "disconnected", G_CALLBACK(on_disconnected), NULL);

    IBusFactory *factory = ibus_factory_new(ibus_bus_get_connection(bus));
    ibus_factory_add_engine(factory, "allinoneime", aioime_engine_get_type());

    if (by_daemon) {
        /* 0 is failure (ibusbus.h): a name not granted — another engine process holding it, the
         * daemon refusing — leaves a process no field can reach, which should say so and go,
         * not sit in the main loop looking started. */
        if (ibus_bus_request_name(bus, "org.allinoneime.IBus.AllInOneIME", 0) == 0) {
            g_warning("AllInOneIME: the daemon did not grant the engine name");
            aioime_shell_stop();
            g_object_unref(factory);
            g_object_unref(bus);
            return 1;
        }
    } else {
        /* Development: register the component from the XML installed beside the binary (the Makefile puts it
         * there), so the daemon can start this process on demand like the installed one. */
        gchar *directory = g_path_get_dirname(argv[0]);
        gchar *path = g_build_filename(directory, "allinoneime.xml", NULL);
        IBusComponent *component = ibus_component_new_from_file(path);
        if (component)
            g_object_ref_sink(component); /* born floating, as IBus serializables are */
        gboolean registered = component && ibus_bus_register_component(bus, component);
        if (!registered)
            g_warning("AllInOneIME: no component registered from %s; run under the daemon that started us",
                      path);
        g_free(path);
        g_free(directory);
        if (!registered) {
            aioime_shell_stop();
            g_clear_object(&component);
            g_object_unref(factory);
            g_object_unref(bus);
            return 1;
        }
        g_object_unref(component);
    }

    ibus_main();
    aioime_engines_destroy_all();
    g_object_unref(factory);
    g_object_unref(bus);
    return 0;
}
