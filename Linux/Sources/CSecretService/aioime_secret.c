#include "aioime_secret.h"

/* For `secret_service_read_alias_dbus_path_sync` (secret-paths.h), which
 * libsecret still marks unstable: whether a default collection exists is
 * what decides if a background keep may store without prompting. */
#define SECRET_API_SUBJECT_TO_CHANGE
#include <libsecret/secret.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/// The items' shape: the core's service and the provider's account name an item, as on the Mac; the rest of
/// what the core keeps with a key rides as attributes of its own.
static const SecretSchema *aioime_schema(void) {
    static SecretSchema schema = {
        "com.allinoneime.apikey", SECRET_SCHEMA_NONE,
        {
            {"service", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"account", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"comment", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"ending", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"saved", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"created", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"modified", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"nonce", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {NULL, 0},
        },
    };
    return &schema;
}

static int fail(GError *error, char **error_out) {
    if (error_out) *error_out = g_strdup(error ? error->message : "the Secret Service failed");
    g_clear_error(&error);
    return -1;
}

static int fail_message(const char *message, char **error_out) {
    if (error_out) *error_out = g_strdup(message);
    return -1;
}

/// The item is there but locked (status 2, see the header): kept apart
/// from "no item" and from other failures so callers never report a
/// locked key as a missing one.
static int fail_locked(const char *message, char **error_out) {
    if (error_out) *error_out = g_strdup(message);
    return 2;
}

/// The items under (service, account), secrets not loaded: the caller unrefs each and frees the list.
/// `unlock` is for the paths that actually read a secret (a read, and a write's snapshot of the
/// old item): a locked keyring then asks the user to unlock instead of failing the load. Listing
/// accounts or attributes never unlocks — it runs often and must not pop a prompt.
static GList *find_items(const char *service, const char *account, gboolean unlock, GError **error) {
    GHashTable *attributes = secret_attributes_build(aioime_schema(), "service", service, "account", account, NULL);
    SecretSearchFlags flags = SECRET_SEARCH_ALL | (unlock ? SECRET_SEARCH_UNLOCK : 0);
    GList *items = secret_service_search_sync(NULL, aioime_schema(), attributes,
                                              flags, NULL, error);
    g_hash_table_unref(attributes);
    return items;
}

static long long stamp_of(SecretItem *item, const char *name) {
    GHashTable *attributes = secret_item_get_attributes(item);
    const gchar *value = g_hash_table_lookup(attributes, name);
    long long stamp = value ? strtoll(value, NULL, 10) : -1;
    g_hash_table_unref(attributes);
    return stamp;
}

/// Which of several items under one (service, account) is the item: the most recently modified,
/// ties broken by object path, so every lookup in every process picks the same one instead of
/// whichever the keyring listed first. Duplicates are left by a write whose cleanup failed (or by
/// an older build); the next successful write removes them.
static SecretItem *newest_item(GList *items) {
    SecretItem *best = NULL;
    for (GList *walk = items; walk; walk = walk->next) {
        SecretItem *item = SECRET_ITEM(walk->data);
        if (!best) {
            best = item;
            continue;
        }
        long long mine = stamp_of(item, "modified"), theirs = stamp_of(best, "modified");
        long long my_nonce = stamp_of(item, "nonce"), their_nonce = stamp_of(best, "nonce");
        if (mine > theirs || (mine == theirs && my_nonce > their_nonce) ||
            (mine == theirs && my_nonce == their_nonce &&
             strcmp(g_dbus_proxy_get_object_path(G_DBUS_PROXY(item)),
                    g_dbus_proxy_get_object_path(G_DBUS_PROXY(best))) > 0)) {
            best = item;
        }
    }
    return best;
}

/// Stores one item with exactly these attributes (NULL comment/ending/saved: the attribute is
/// left off, not written empty, so a rewrite that doesn't know a field doesn't erase it).
/// A nonce no other store in this process (or another, barring a nanosecond-and-pid
/// collision) reuses: it makes every stored item's attribute set differ from every
/// item already there, so libsecret can never replace an old item in place — the
/// same-second rewrite (identical attributes, `modified` at second granularity)
/// that used to land on the old item's path and then be deleted as "the old item",
/// reporting success with the key gone. The leading nanoseconds also order items
/// whose `modified` seconds tie (`newest_item`).
static gchar *make_nonce(void) {
    static volatile unsigned counter = 0;
    struct timespec now;
    clock_gettime(CLOCK_REALTIME, &now);
    long long nanos = (long long)now.tv_sec * 1000000000LL + now.tv_nsec;
    unsigned mine = __atomic_add_fetch(&counter, 1, __ATOMIC_RELAXED);
    return g_strdup_printf("%lld-%ld-%u", nanos, (long)getpid(), mine);
}

static const gchar *item_nonce(SecretItem *item) {
    /* Leaked per call would add up; the caller compares at once. The attribute table
     * is the item's own copy, so the string is copied out and the table freed. */
    GHashTable *attributes = secret_item_get_attributes(item);
    gchar *nonce = g_strdup(g_hash_table_lookup(attributes, "nonce"));
    g_hash_table_unref(attributes);
    return nonce;  /* caller's to g_free, despite the const */
}

static gboolean store_item(const char *service, const char *account, const char *secret, const char *label,
                           const char *comment, const char *ending, const char *saved,
                           const char *created, const char *modified, const char *nonce, GError **error) {
    GHashTable *attributes = secret_attributes_build(aioime_schema(), "service", service, "account", account,
                                                     "created", created, "modified", modified,
                                                     "nonce", nonce, NULL);
    if (comment) g_hash_table_insert(attributes, g_strdup("comment"), g_strdup(comment));
    if (ending) g_hash_table_insert(attributes, g_strdup("ending"), g_strdup(ending));
    if (saved) g_hash_table_insert(attributes, g_strdup("saved"), g_strdup(saved));
    gboolean stored = secret_password_storev_sync(aioime_schema(), attributes, SECRET_COLLECTION_DEFAULT,
                                                  label, secret, NULL, error);
    g_hash_table_unref(attributes);
    return stored;
}

/// Deletes every item in the list, checking each: TRUE only when all are gone. The first failure
/// is kept in `error`; the rest are still tried, so a write's cleanup removes what it can.
static gboolean delete_items(GList *items, GError **error) {
    gboolean all = TRUE;
    for (GList *walk = items; walk; walk = walk->next) {
        GError *one = NULL;
        if (!secret_item_delete_sync(SECRET_ITEM(walk->data), NULL, &one)) {
            all = FALSE;
            if (one && !*error) *error = one;
            else g_clear_error(&one);
        }
    }
    return all;
}

/// Deletes every item in the list except the one at `keep_path` (the item just
/// stored: belt to the nonce's braces — even if a keyring did replace in place,
/// the replacement is never the thing deleted as "old").
static gboolean delete_items_except(GList *items, const char *keep_path, GError **error) {
    gboolean all = TRUE;
    for (GList *walk = items; walk; walk = walk->next) {
        if (keep_path &&
            !strcmp(g_dbus_proxy_get_object_path(G_DBUS_PROXY(walk->data)), keep_path))
            continue;
        GError *one = NULL;
        if (!secret_item_delete_sync(SECRET_ITEM(walk->data), NULL, &one)) {
            all = FALSE;
            if (one && !*error) *error = one;
            else g_clear_error(&one);
        }
    }
    return all;
}

/// The item in `items` carrying `nonce`, or NULL.
static SecretItem *item_with_nonce(GList *items, const char *nonce) {
    for (GList *walk = items; walk; walk = walk->next) {
        const gchar *mine = item_nonce(SECRET_ITEM(walk->data));
        gboolean match = mine && nonce && !strcmp(mine, nonce);
        g_free((gchar *)mine);
        if (match) return SECRET_ITEM(walk->data);
    }
    return NULL;
}

/// One old item kept in memory while its replacement is stored, so a cleanup that fails halfway
/// can put the old value back instead of leaving the account with whichever item survived.
struct snapshot {
    gchar *label, *secret, *comment, *ending, *saved, *created, *modified, *path, *nonce;
};

static void snapshot_free(struct snapshot *snap) {
    g_free(snap->label); g_free(snap->secret); g_free(snap->comment); g_free(snap->ending);
    g_free(snap->saved); g_free(snap->created); g_free(snap->modified); g_free(snap->path);
    g_free(snap->nonce);
    memset(snap, 0, sizeof *snap);
}

/// Reads `item` whole (secret included) into `snap`. FALSE with `error` when the secret can't be
/// read: the write then doesn't start, and the old key is exactly as it was.
static gboolean snapshot_take(SecretItem *item, struct snapshot *snap, GError **error) {
    memset(snap, 0, sizeof *snap);
    if (!secret_item_load_secret_sync(item, NULL, error)) return FALSE;
    SecretValue *value = secret_item_get_secret(item);
    const gchar *text = value ? secret_value_get_text(value) : NULL;
    if (!text) {
        g_set_error(error, G_IO_ERROR, G_IO_ERROR_FAILED, "the stored key could not be read back");
        secret_value_unref(value);
        return FALSE;
    }
    snap->secret = g_strdup(text);
    secret_value_unref(value);
    snap->label = secret_item_get_label(item);
    GHashTable *attributes = secret_item_get_attributes(item);
    snap->comment = g_strdup(g_hash_table_lookup(attributes, "comment"));
    snap->ending = g_strdup(g_hash_table_lookup(attributes, "ending"));
    snap->saved = g_strdup(g_hash_table_lookup(attributes, "saved"));
    snap->created = g_strdup(g_hash_table_lookup(attributes, "created"));
    snap->modified = g_strdup(g_hash_table_lookup(attributes, "modified"));
    snap->path = g_strdup(g_dbus_proxy_get_object_path(G_DBUS_PROXY(item)));
    /* The nonce rides along so a restore re-stores the snapshot under its
     * original ordering (`newest_item`): a fresh nonce would let a rolled-back
     * old value outrank a concurrent process's newer write in the same second
     * and resurrect it (batch 7 S3). */
    snap->nonce = (gchar *)item_nonce(item);
    g_hash_table_unref(attributes);
    return TRUE;
}

/* Puts a snapshot back, verified: stored under the snapshot's own nonce (its
 * original place in `newest_item`'s order, so it can never outrank a write
 * another process landed meanwhile), then found again by that nonce. TRUE
 * only when the restored item is provably there; the caller reports the
 * restore as done only then. Where a newer item than the snapshot already
 * stands (a concurrent write superseded it), nothing is stored: restoring
 * would only add a stale duplicate for the next write to clean.
 *
 * Cross-process window, narrowed but not closed (the Secret Service has no
 * transaction or compare-and-swap to close it with): two processes writing
 * one account concurrently each delete only the items they listed at their
 * start and roll back only their own nonce's item, so neither deletes the
 * other's new item; the survivor is whichever `newest_item` orders last,
 * the same in every process. What cannot be told apart: our new item
 * vanishing because a concurrent clear deleted it, versus the cleanup
 * deleting it — the snapshot restore then resurrects a cleared key, ordered
 * as the old item so any concurrent write still outranks it. */
static gboolean restore_snapshot(const char *service, const char *account, struct snapshot *snap,
                                 const char *fallback_created, const char *fallback_modified,
                                 GError **error) {
    GList *present = find_items(service, account, FALSE, error);
    if (*error) { g_list_free_full(present, g_object_unref); return FALSE; }
    long long snap_modified = snap->modified ? strtoll(snap->modified, NULL, 10) : -1;
    for (GList *walk = present; walk; walk = walk->next) {
        SecretItem *item = SECRET_ITEM(walk->data);
        if (snap->path && !strcmp(g_dbus_proxy_get_object_path(G_DBUS_PROXY(item)), snap->path)) {
            g_list_free_full(present, g_object_unref);
            return TRUE;  /* the snapshot's own item never went */
        }
        long long modified = stamp_of(item, "modified");
        const gchar *nonce = item_nonce(item);
        gboolean newer = modified > snap_modified ||
            (modified == snap_modified && snap->nonce && nonce &&
             strcmp(nonce, snap->nonce) > 0);
        g_free((gchar *)nonce);
        if (newer) {
            g_list_free_full(present, g_object_unref);
            return TRUE;  /* superseded: the newer write stands, nothing to restore */
        }
    }
    g_list_free_full(present, g_object_unref);
    gchar *nonce = snap->nonce ? g_strdup(snap->nonce) : make_nonce();
    gboolean stored = store_item(service, account, snap->secret, snap->label, snap->comment,
                                 snap->ending, snap->saved,
                                 snap->created ? snap->created : fallback_created,
                                 snap->modified ? snap->modified : fallback_modified,
                                 nonce, error);
    gboolean verified = FALSE;
    if (stored && !*error) {
        GList *check = find_items(service, account, FALSE, error);
        verified = !*error && check && item_with_nonce(check, nonce) != NULL;
        g_list_free_full(check, g_object_unref);
        if (!verified && !*error)
            g_set_error(error, G_IO_ERROR, G_IO_ERROR_FAILED,
                        "the restored key could not be found again");
    }
    g_free(nonce);
    return verified;
}

/// Whether storing into the default collection would go through without
/// the keyring asking the user anything: the collection exists (the
/// "default" alias names one) and it isn't locked. Storing where no
/// default collection exists is what makes gnome-keyring pop its
/// create-a-keyring dialog, and storing into a locked one its unlock
/// dialog — either stealing the focus from whatever the user is typing
/// in. A caller that isn't a user action (the week stats' salt, kept a
/// moment after a count) must not cause that; it checks here first and
/// simply doesn't keep its item where this says no. libsecret has no
/// no-prompt flag: the prompt is the server's, so not asking is the
/// only way not to prompt. TRUE also where the check itself fails is
/// never answered: an error is a no, with its words in `error_out`.
static gboolean default_collection_ready(char **error_out) {
    GError *error = NULL;
    SecretService *service = secret_service_get_sync(SECRET_SERVICE_LOAD_COLLECTIONS,
                                                     NULL, &error);
    if (!service) {
        if (error_out)
            *error_out = g_strdup(error ? error->message : "the Secret Service failed");
        g_clear_error(&error);
        return FALSE;
    }
    gchar *path = secret_service_read_alias_dbus_path_sync(service, SECRET_COLLECTION_DEFAULT,
                                                           NULL, &error);
    gboolean ready = FALSE;
    if (!error && path && strcmp(path, "/") != 0) {
        ready = TRUE;
        GList *collections = secret_service_get_collections(service);
        for (GList *walk = collections; walk; walk = walk->next) {
            SecretCollection *collection = SECRET_COLLECTION(walk->data);
            const gchar *collection_path =
                g_dbus_proxy_get_object_path(G_DBUS_PROXY(collection));
            if (collection_path && !strcmp(collection_path, path)
                && secret_collection_get_locked(collection))
                ready = FALSE;
        }
        /* `secret_service_get_collections` is transfer-full: the list
         * and each collection in it are the caller's to release. */
        g_list_free_full(collections, g_object_unref);
    }
    if (!ready && error_out) {
        *error_out = error
            ? g_strdup(error->message)
            : g_strdup("no unlocked default keyring collection; not prompting to create or unlock one");
    }
    g_clear_error(&error);
    g_free(path);
    g_object_unref(service);
    return ready;
}

static int write_impl(const char *service, const char *account, const char *secret, const char *label,
                      const char *comment, const char *ending, const char *saved,
                      gboolean prompt_allowed, char **error_out) {
    if (!prompt_allowed && !default_collection_ready(error_out)) return -1;
    GError *error = NULL;
    GList *old = find_items(service, account, prompt_allowed, &error);
    if (error) return fail(error, error_out);
    // The item's created stamp is its first save's, kept across the saves after (the core's KeyCache tells
    // a changed item from an unchanged one by its stamps). The newest old item is also snapshotted
    // whole: the replacement is stored first and the old items deleted after, so no failure window
    // leaves the account keyless — and if that cleanup fails, the snapshot goes back.
    struct snapshot snap;
    gboolean have_snap = FALSE;
    gchar created[24] = "";
    if (old) {
        if (!prompt_allowed && secret_item_get_locked(newest_item(old))) {
            g_list_free_full(old, g_object_unref);
            return fail_locked("the keyring is locked; not prompting to unlock it", error_out);
        }
        if (!snapshot_take(newest_item(old), &snap, &error)) {
            g_list_free_full(old, g_object_unref);
            return fail(error, error_out);
        }
        have_snap = TRUE;
        g_snprintf(created, sizeof created, "%s", snap.created ? snap.created : "");
    }
    gchar modified[24];
    g_snprintf(modified, sizeof modified, "%lld", (long long)time(NULL));
    if (!created[0]) g_strlcpy(created, modified, sizeof created);
    // Stored before anything is deleted, under a fresh nonce (`make_nonce`): the
    // attribute set therefore never equals an old item's, so the store cannot
    // replace one in place — not even a same-second rewrite with every other
    // attribute identical, which is exactly the rewrite that used to be deleted
    // as "the old item" below and reported as success with the key gone.
    gchar *nonce = make_nonce();
    gboolean stored = store_item(service, account, secret, label, comment, ending, saved,
                                 created, modified, nonce, &error);
    if (!stored || error) {
        g_free(nonce);
        if (have_snap) snapshot_free(&snap);
        g_list_free_full(old, g_object_unref);
        if (error) return fail(error, error_out);
        return fail_message("the Secret Service refused the key", error_out);
    }
    // The store said yes; prove the item is there (by its nonce) before anything
    // old is deleted. A store that can't be verified deletes nothing.
    GList *now = find_items(service, account, FALSE, &error);
    SecretItem *fresh = (!error && now) ? item_with_nonce(now, nonce) : NULL;
    if (!fresh) {
        g_list_free_full(now, g_object_unref);
        g_free(nonce);
        if (have_snap) snapshot_free(&snap);
        g_list_free_full(old, g_object_unref);
        if (error) {
            /* The store itself succeeded, so the new key is stored and, as
             * the newest item, already the one lookups return — only the
             * verification search failed. Said as that, not as a save that
             * didn't happen (batch 7 S3); the old item is kept beside it
             * for the next successful write to clean up. */
            gchar *message = g_strdup_printf(
                "the new key was stored and is already in effect, but verifying it failed: %s",
                error->message);
            g_clear_error(&error);
            int failed = fail_message(message, error_out);
            g_free(message);
            return failed;
        }
        return fail_message("the stored key could not be found again; the old key was kept", error_out);
    }
    gchar *fresh_path = g_strdup(g_dbus_proxy_get_object_path(G_DBUS_PROXY(fresh)));
    g_list_free_full(now, g_object_unref);
    if (old && !delete_items_except(old, fresh_path, &error)) {
        // The new item is in but an old one wouldn't go: roll back to the snapshot rather than
        // leave two values racing (lookups would pick by stamp, but the save is reported failed,
        // so what is kept must be what was kept before). The new item is the one carrying this
        // write's nonce. Every step is checked: a lookup that fails is a rollback that did not
        // happen and is never claimed as one, and where the cleanup deleted some old items
        // before failing — the snapshot's own among them — the snapshot is stored again (under
        // a fresh nonce, verified), so the account keeps its key either way.
        GError *rollback_error = NULL;
        gboolean rolled = FALSE;
        GList *present = find_items(service, account, FALSE, &rollback_error);
        if (!rollback_error && present) {
            SecretItem *added = item_with_nonce(present, nonce);
            rolled = !added || secret_item_delete_sync(added, NULL, &rollback_error);
        }
        g_list_free_full(present, g_object_unref);
        if (rolled && have_snap) {
            rolled = restore_snapshot(service, account, &snap, created, modified,
                                      &rollback_error);
        }
        g_free(fresh_path);
        g_free(nonce);
        if (have_snap) snapshot_free(&snap);
        g_list_free_full(old, g_object_unref);
        if (!rolled) {
            g_clear_error(&error);
            if (rollback_error) {
                gchar *message = g_strdup_printf(
                    "the old key couldn't be replaced, and restoring it failed too: %s",
                    rollback_error->message);
                g_clear_error(&rollback_error);
                int failed = fail_message(message, error_out);
                g_free(message);
                return failed;
            }
            return fail_message("the old key couldn't be replaced or restored", error_out);
        }
        g_clear_error(&rollback_error);
        return fail(error, error_out);
    }
    // Deleted, and the new item still there — checked, not assumed: success is
    // only reported for a key that can be found. Where it vanished under the
    // cleanup, the snapshot goes back before the failure is reported.
    GList *check = find_items(service, account, FALSE, &error);
    gboolean present = !error && check && item_with_nonce(check, nonce) != NULL;
    g_list_free_full(check, g_object_unref);
    if (!present) {
        if (error) {
            /* The old items are deleted and the new one was verified before
             * that: the new key is in effect and only this last search
             * failed. No restore is attempted on a guess, and the failure
             * is not reported as a save that didn't happen (batch 7 S3). */
            gchar *message = g_strdup_printf(
                "the new key was stored, the old one removed, and the new key is in effect, "
                "but the final verification failed: %s", error->message);
            g_clear_error(&error);
            g_free(fresh_path);
            g_free(nonce);
            if (have_snap) snapshot_free(&snap);
            g_list_free_full(old, g_object_unref);
            int failed = fail_message(message, error_out);
            g_free(message);
            return failed;
        }
        /* Vanished under the cleanup: the snapshot goes back, verified, and
         * the message says whether it actually did (batch 7 S3 — it used to
         * claim "the old key was restored" without checking). */
        gboolean restored = FALSE;
        GError *restore_error = NULL;
        if (have_snap)
            restored = restore_snapshot(service, account, &snap, created, modified,
                                        &restore_error);
        g_free(fresh_path);
        g_free(nonce);
        if (have_snap) snapshot_free(&snap);
        g_list_free_full(old, g_object_unref);
        if (restored)
            return fail_message("the stored key vanished during the save; the old key was restored",
                                error_out);
        if (restore_error) {
            gchar *message = g_strdup_printf(
                "the stored key vanished during the save, and restoring the old key failed too: %s",
                restore_error->message);
            g_clear_error(&restore_error);
            int failed = fail_message(message, error_out);
            g_free(message);
            return failed;
        }
        return fail_message("the stored key vanished during the save and there was no old key to restore",
                            error_out);
    }
    g_free(fresh_path);
    g_free(nonce);
    if (have_snap) snapshot_free(&snap);
    g_list_free_full(old, g_object_unref);
    return 0;
}

/// A user's own save (Settings): the keyring may ask to create or unlock
/// its collection — the user is there, doing this.
int aioime_secret_write(const char *service, const char *account, const char *secret, const char *label,
                        const char *comment, const char *ending, const char *saved, char **error_out) {
    return write_impl(service, account, secret, label, comment, ending, saved, TRUE, error_out);
}

/// A background keep (the week stats' salt): never prompts. Where no
/// unlocked default collection exists the item simply isn't kept, and
/// the caller goes on without it — a clean user's first typing must not
/// be interrupted by a create-a-keyring dialog stealing the focus.
int aioime_secret_write_no_prompt(const char *service, const char *account, const char *secret,
                                  const char *label, const char *comment, const char *ending,
                                  const char *saved, char **error_out) {
    return write_impl(service, account, secret, label, comment, ending, saved, FALSE, error_out);
}

int aioime_secret_read(const char *service, const char *account, char **secret_out, char **error_out) {
    GError *error = NULL;
    /* Never unlocks: a read happens behind typing (an AI request, the
     * week salt), and an unlock — or, on a clean user, a create — dialog
     * there steals the focus and the typing with it. No item is missing;
     * a locked item is an error saying so, and unlocking is left to a
     * user action (saving a key in Settings, the keyring's own app). */
    GList *items = find_items(service, account, FALSE, &error);
    if (error) return fail(error, error_out);
    if (!items) return 1;
    SecretItem *item = newest_item(items);
    if (secret_item_get_locked(item)) {
        g_list_free_full(items, g_object_unref);
        return fail_locked("the keyring is locked; unlock it in Settings or your keyring app",
                           error_out);
    }
    if (!secret_item_load_secret_sync(item, NULL, &error)) {
        g_list_free_full(items, g_object_unref);
        return fail(error, error_out);
    }
    SecretValue *value = secret_item_get_secret(item);
    const gchar *text = value ? secret_value_get_text(value) : NULL;
    if (!text) {
        secret_value_unref(value);
        g_list_free_full(items, g_object_unref);
        return fail_message("the stored key could not be read back", error_out);
    }
    *secret_out = g_strdup(text);
    secret_value_unref(value);
    g_list_free_full(items, g_object_unref);
    return 0;
}

int aioime_secret_clear(const char *service, const char *account, char **error_out) {
    GError *error = NULL;
    GList *items = find_items(service, account, FALSE, &error);
    if (error) return fail(error, error_out);
    if (!items) return 1;
    gboolean cleared = delete_items(items, &error);
    g_list_free_full(items, g_object_unref);
    if (!cleared) {
        if (error) return fail(error, error_out);
        return fail_message("the Secret Service refused to clear the key", error_out);
    }
    return 0;
}

int aioime_secret_attributes(const char *service, const char *account, char **label_out, char **comment_out,
                             char **ending_out, char **saved_out, long long *created_out,
                             long long *modified_out, char **error_out) {
    GError *error = NULL;
    GList *items = find_items(service, account, FALSE, &error);
    if (error) return fail(error, error_out);
    if (!items) return 1;
    SecretItem *item = newest_item(items);
    GHashTable *attributes = secret_item_get_attributes(item);
    // An attribute the item doesn't carry comes back NULL, not "": absent and empty are different
    // facts, and a rewrite (setComment) must not turn the first into the second.
    *label_out = secret_item_get_label(item);
    *comment_out = g_strdup(g_hash_table_lookup(attributes, "comment"));
    *ending_out = g_strdup(g_hash_table_lookup(attributes, "ending"));
    *saved_out = g_strdup(g_hash_table_lookup(attributes, "saved"));
    const gchar *created = g_hash_table_lookup(attributes, "created");
    const gchar *modified = g_hash_table_lookup(attributes, "modified");
    *created_out = created ? strtoll(created, NULL, 10) : -1;
    *modified_out = modified ? strtoll(modified, NULL, 10) : -1;
    g_hash_table_unref(attributes);
    g_list_free_full(items, g_object_unref);
    return 0;
}

int aioime_secret_accounts(const char *service, char **joined_out, char **error_out) {
    GError *error = NULL;
    GHashTable *attributes = secret_attributes_build(aioime_schema(), "service", service, NULL);
    GList *items = secret_service_search_sync(NULL, aioime_schema(), attributes,
                                              SECRET_SEARCH_ALL, NULL, &error);
    g_hash_table_unref(attributes);
    if (error) return fail(error, error_out);
    // One line per account, however many items an account has (a failed cleanup's duplicates
    // must not list the provider twice).
    GHashTable *seen = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    GString *joined = g_string_new("");
    for (GList *walk = items; walk; walk = walk->next) {
        GHashTable *item_attributes = secret_item_get_attributes(SECRET_ITEM(walk->data));
        const gchar *account = g_hash_table_lookup(item_attributes, "account");
        if (account && !g_hash_table_contains(seen, account)) {
            g_hash_table_insert(seen, g_strdup(account), NULL);
            if (joined->len) g_string_append_c(joined, '\n');
            g_string_append(joined, account);
        }
        g_hash_table_unref(item_attributes);
    }
    g_hash_table_destroy(seen);
    g_list_free_full(items, g_object_unref);
    *joined_out = g_string_free(joined, FALSE);
    return 0;
}

void aioime_secret_string_free(char *string) { g_free(string); }
