// The Linux shell's desktop notification, in C: one synchronous D-Bus call to the session's
// notification server (`org.freedesktop.Notifications.Notify`, through GIO), for
// `LinuxDesktopNotification.swift`. The summary and body travel as D-Bus parameters on the
// session bus — never in a process's argv, where every local user could read them in `/proc`
// (which is why the `notify-send` fallback the Swift side keeps carries generic words only).
//
// Returns 0 when the server took the notification, -1 on any failure (no session bus, no
// notification server, a refusal, the timeout), with a message in `error_out` then; the message
// never carries the summary or body. A string handed out is the caller's to release with
// `aioime_notify_string_free`. The call blocks until the server answers or `timeout_msec`
// passes, whichever comes first — the bound covers finding the bus and connecting, not only
// the Notify call itself — so callers keep it off the key thread, as they did the process
// launch it replaces.

#ifndef AIOIME_NOTIFY_H
#define AIOIME_NOTIFY_H

/// Shows `summary`/`body` as a desktop notification from `app_name`, replacing nothing, with
/// no icon, no actions and the server's own expiry (the shape `notify-send` sends). A
/// `timeout_msec` of 0 or less means the caller's default is used by the Swift side; here it
/// is taken as no time at all and fails rather than blocking without a bound.
int aioime_notify_send(const char *app_name, const char *summary, const char *body,
                       int timeout_msec, char **error_out);

void aioime_notify_string_free(char *string);

#endif
