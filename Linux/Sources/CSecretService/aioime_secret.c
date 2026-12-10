#include "aioime_secret.h"

#include <libsecret/secret.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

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

/// The items under (service, account), secrets not loaded: the caller unrefs each and frees the list.
static GList *find_items(const char *service, const char *account, GError **error) {
    GHashTable *attributes = secret_attributes_build(aioime_schema(), "service", service, "account", account, NULL);
    GList *items = secret_service_search_sync(NULL, aioime_schema(), attributes,
                                              SECRET_SEARCH_ALL, NULL, error);
    g_hash_table_unref(attributes);
    return items;
}

int aioime_secret_write(const char *service, const char *account, const char *secret, const char *label,
                        const char *comment, const char *ending, const char *saved, char **error_out) {
    GError *error = NULL;
    // The item's created stamp is its first save's, kept across the saves after (the core's KeyCache tells
    // a changed item from an unchanged one by its stamps): read it before the clear below removes the item.
    // (The keyring's own created/modified properties aren't read: what libsecret hands back for them isn't
    // reliable on every keyring, so the stamps ride as attributes, set here.)
    gchar created[24];
    GList *old = find_items(service, account, &error);
    if (error) return fail(error, error_out);
    if (old) {
        GHashTable *old_attributes = secret_item_get_attributes(SECRET_ITEM(old->data));
        const gchar *kept = g_hash_table_lookup(old_attributes, "created");
        g_snprintf(created, sizeof created, "%s", kept ? kept : "");
        g_hash_table_unref(old_attributes);
        g_list_free_full(old, g_object_unref);
    } else {
        created[0] = '\0';
    }
    gchar modified[24];
    g_snprintf(modified, sizeof modified, "%lld", (long long)time(NULL));
    if (!created[0]) g_strlcpy(created, modified, sizeof created);
    // Cleared first, by name alone: the store replaces an item only when every attribute matches, and the
    // attributes change on each save — without the clear, each save would leave another item behind.
    secret_password_clear_sync(aioime_schema(), NULL, &error, "service", service, "account", account, NULL);
    if (error) return fail(error, error_out);
    gboolean stored = secret_password_store_sync(aioime_schema(), SECRET_COLLECTION_DEFAULT, label, secret,
                                                 NULL, &error, "service", service, "account", account,
                                                 "comment", comment, "ending", ending, "saved", saved,
                                                 "created", created, "modified", modified, NULL);
    if (error) return fail(error, error_out);
    return stored ? 0 : -1;
}

int aioime_secret_read(const char *service, const char *account, char **secret_out, char **error_out) {
    GError *error = NULL;
    gchar *secret = secret_password_lookup_sync(aioime_schema(), NULL, &error,
                                                "service", service, "account", account, NULL);
    if (error) return fail(error, error_out);
    if (!secret) return 1;
    *secret_out = secret;
    return 0;
}

int aioime_secret_clear(const char *service, const char *account, char **error_out) {
    GError *error = NULL;
    GList *items = find_items(service, account, &error);
    if (error) return fail(error, error_out);
    gboolean found = items != NULL;
    g_list_free_full(items, g_object_unref);
    if (!found) return 1;
    secret_password_clear_sync(aioime_schema(), NULL, &error, "service", service, "account", account, NULL);
    if (error) return fail(error, error_out);
    return 0;
}

int aioime_secret_attributes(const char *service, const char *account, char **label_out, char **comment_out,
                             char **ending_out, char **saved_out, long long *created_out,
                             long long *modified_out, char **error_out) {
    GError *error = NULL;
    GList *items = find_items(service, account, &error);
    if (error) return fail(error, error_out);
    if (!items) return 1;
    SecretItem *item = SECRET_ITEM(items->data);
    GHashTable *attributes = secret_item_get_attributes(item);
    const gchar *comment = g_hash_table_lookup(attributes, "comment");
    const gchar *ending = g_hash_table_lookup(attributes, "ending");
    const gchar *saved = g_hash_table_lookup(attributes, "saved");
    *label_out = g_strdup(secret_item_get_label(item));
    *comment_out = g_strdup(comment ? comment : "");
    *ending_out = g_strdup(ending ? ending : "");
    *saved_out = g_strdup(saved ? saved : "");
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
    GString *joined = g_string_new("");
    for (GList *walk = items; walk; walk = walk->next) {
        GHashTable *item_attributes = secret_item_get_attributes(SECRET_ITEM(walk->data));
        const gchar *account = g_hash_table_lookup(item_attributes, "account");
        if (account) {
            if (joined->len) g_string_append_c(joined, '\n');
            g_string_append(joined, account);
        }
        g_hash_table_unref(item_attributes);
    }
    g_list_free_full(items, g_object_unref);
    *joined_out = g_string_free(joined, FALSE);
    return 0;
}

void aioime_secret_string_free(char *string) { g_free(string); }
