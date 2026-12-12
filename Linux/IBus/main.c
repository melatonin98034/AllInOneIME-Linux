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

/* The shell stopped once, however the process ends: the disconnect stops it, and the way out
 * after `ibus_main` returns would stop it again. */
static gboolean shell_stopped = FALSE;
static void stop_shell_once(void) {
    if (!shell_stopped) {
        shell_stopped = TRUE;
        aioime_shell_stop(); /* the question sessions' processes end with the engine */
    }
}

static void on_disconnected(IBusBus *bus, gpointer data) {
    (void)bus;
    (void)data;
    aioime_engines_destroy_all(); /* the fields' sessions end first */
    stop_shell_once();
    ibus_quit();
}

int main(int argc, char **argv) {
    /* `@js` runs its code in this executable as a child process (`--run-js`, the code on standard
     * input): answered alone, before the shell or IBus starts, as the Mac's main answers it. */
    if (argc > 1 && strcmp(argv[1], "--run-js") == 0)
        return aioime_run_js();

    gboolean by_daemon = FALSE;
    for (int index = 1; index < argc; index++)
        if (strcmp(argv[index], "--ibus") == 0)
            by_daemon = TRUE;

    aioime_shell_start();

    ibus_init();
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) {
        g_warning("AllInOneIME: not connected to the IBus daemon");
        stop_shell_once();
        aioime_rime_finalize();
        g_object_unref(bus);
        return 1;
    }
    g_signal_connect(bus, "disconnected", G_CALLBACK(on_disconnected), NULL);

    IBusFactory *factory = ibus_factory_new(ibus_bus_get_connection(bus));
    ibus_factory_add_engine(factory, "allinoneime", aioime_engine_get_type());

    if (by_daemon) {
        /* Only the primary owner (reply 1) is started. `DO_NOT_QUEUE`: a second engine process
         * is refused at once instead of queued behind the first — queued, it sat in its main
         * loop unreachable, looking started, and would have taken over unasked when the first
         * went. A name not granted leaves a process no field can reach: say so and go. */
        if (!aioime_name_reply_is_primary(ibus_bus_request_name(
                bus, "org.allinoneime.IBus.AllInOneIME", IBUS_BUS_NAME_FLAG_DO_NOT_QUEUE))) {
            g_warning("AllInOneIME: the daemon did not grant the engine name");
            stop_shell_once();
            aioime_rime_finalize();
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
            stop_shell_once();
            aioime_rime_finalize();
            g_clear_object(&component);
            g_object_unref(factory);
            g_object_unref(bus);
            return 1;
        }
        g_object_unref(component);
    }

    ibus_main();
    /* However the loop ended (disconnect, logout, `ibus restart`): the engines down first, the
     * shell stopped, and librime finalized before the process's own teardown runs its static
     * destructors under live sessions and a possibly-running deployment. */
    aioime_engines_destroy_all();
    stop_shell_once();
    aioime_rime_finalize();
    g_object_unref(factory);
    g_object_unref(bus);
    return 0;
}
