#include "aioime_notify.h"

#include <gio/gio.h>
#include <stdlib.h>

/// The deadline over the whole send. GIO's synchronous calls take a cancellable but no
/// timeout of their own (only the method call does), so a watchdog thread cancels the
/// cancellable when the deadline passes: finding the bus address, connecting and the Notify
/// call together never block the caller past `timeout_msec` by more than the cancellation
/// takes to land. The caller marks the send done and joins the watchdog, so the thread and
/// its cancellable never outlive the call.
typedef struct {
    GMutex mutex;
    GCond cond;
    gboolean done;
    gint64 deadline_us;
    GCancellable *cancellable;
} Deadline;

static gpointer deadline_watch(gpointer data) {
    Deadline *deadline = data;
    g_mutex_lock(&deadline->mutex);
    while (!deadline->done) {
        if (!g_cond_wait_until(&deadline->cond, &deadline->mutex, deadline->deadline_us)) {
            break;  // the deadline passed with the send still running
        }
    }
    gboolean expired = !deadline->done;
    g_mutex_unlock(&deadline->mutex);
    if (expired) g_cancellable_cancel(deadline->cancellable);
    return NULL;
}

/// Milliseconds left until the deadline, at least 1: the method call's own timeout, so GIO
/// reports the timeout itself where the watchdog's cancellation hasn't landed yet.
static gint remaining_msec(Deadline *deadline) {
    gint64 left_us = deadline->deadline_us - g_get_monotonic_time();
    if (left_us <= 0) return 1;
    gint64 left_msec = left_us / 1000;
    return left_msec > G_MAXINT ? G_MAXINT : (gint)(left_msec < 1 ? 1 : left_msec);
}

static int fail(GError *error, char **error_out) {
    if (error_out) *error_out = g_strdup(error ? error->message : "the notification failed");
    g_clear_error(&error);
    return -1;
}

/// The Notify call on an open connection: the parameters in the desktop notifications
/// specification's shape — app name, replaces-id 0 (a new bubble), no icon, the summary and
/// body as they stand (the Swift side escapes the body's markup), no actions, no hints, and
/// -1 for the server's own expiry, as `notify-send` sends.
static int call_notify(GDBusConnection *connection, const char *app_name, const char *summary,
                       const char *body, Deadline *deadline, char **error_out) {
    GVariantBuilder actions, hints;
    g_variant_builder_init(&actions, G_VARIANT_TYPE("as"));
    g_variant_builder_init(&hints, G_VARIANT_TYPE("a{sv}"));
    // Sunk, so this send owns the reference it releases after the call (whose own taking
    // of the parameters is transfer-none).
    GVariant *parameters = g_variant_ref_sink(g_variant_new(
        "(susssasa{sv}i)", app_name, (guint32)0, "", summary, body, &actions, &hints, (gint32)-1));
    GError *error = NULL;
    // No NO_AUTO_START: a notification server that isn't running yet is the bus's to start,
    // as it is for `notify-send`; the deadline bounds how long that may take.
    GVariant *reply = g_dbus_connection_call_sync(
        connection, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify", parameters, G_VARIANT_TYPE("(u)"),
        G_DBUS_CALL_FLAGS_NONE, remaining_msec(deadline), deadline->cancellable, &error);
    g_variant_unref(parameters);
    if (!reply) return fail(error, error_out);
    g_variant_unref(reply);
    return 0;
}

int aioime_notify_send(const char *app_name, const char *summary, const char *body,
                       int timeout_msec, char **error_out) {
    if (error_out) *error_out = NULL;
    if (!app_name || !summary || !body || timeout_msec <= 0) {
        if (error_out) *error_out = g_strdup("the notification has nothing to show");
        return -1;
    }
    Deadline deadline;
    g_mutex_init(&deadline.mutex);
    g_cond_init(&deadline.cond);
    deadline.done = FALSE;
    deadline.deadline_us = g_get_monotonic_time() + (gint64)timeout_msec * 1000;
    deadline.cancellable = g_cancellable_new();
    GError *error = NULL;
    // Where the thread can't be made, the send goes on without the watchdog: the Notify
    // call's own timeout still bounds the part that waits on the server.
    GThread *watchdog = g_thread_try_new("aioime-notify-deadline", deadline_watch, &deadline, &error);
    g_clear_error(&error);

    // A connection of this send's own, not the shared session-bus one: notifications are
    // rare, and a shared connection that closed (the bus restarted under a long-lived
    // engine) would fail every later send into the generic fallback for the process's life.
    gchar *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, deadline.cancellable, &error);
    GDBusConnection *connection = NULL;
    if (address) {
        connection = g_dbus_connection_new_for_address_sync(
            address, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
                         G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
            NULL, deadline.cancellable, &error);
        g_free(address);
    }
    int result = connection ? call_notify(connection, app_name, summary, body, &deadline, error_out)
                            : fail(error, error_out);
    if (connection) {
        // Closed explicitly, so the connection's worker thread ends with the send; a close
        // that fails (the deadline cancelled it) changes nothing about the notification.
        g_dbus_connection_close_sync(connection, deadline.cancellable, NULL);
        g_object_unref(connection);
    }

    g_mutex_lock(&deadline.mutex);
    deadline.done = TRUE;
    g_cond_broadcast(&deadline.cond);
    g_mutex_unlock(&deadline.mutex);
    if (watchdog) g_thread_join(watchdog);
    g_object_unref(deadline.cancellable);
    g_cond_clear(&deadline.cond);
    g_mutex_clear(&deadline.mutex);
    return result;
}

void aioime_notify_string_free(char *string) { g_free(string); }
