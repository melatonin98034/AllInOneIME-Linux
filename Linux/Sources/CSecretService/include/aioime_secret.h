// The Linux shell's secret store, in C: libsecret's synchronous calls behind fixed signatures (its own
// entry points are variadic, which Swift cannot call), for `SecretServiceStore.swift` to put behind the
// core's `SecretStore` closures. Items are the core's API keys: one per (service, account), with the
// item's comment (the host a key is bound to), its ending and its save time carried as attributes, as the
// Mac's keychain items carry them in theirs.
//
// Every function returns 0 when it did its work (for a read or an attribute lookup: the item is there),
// 1 when there is no such item, and -1 on an error, with a message in `error_out` then. Every string a
// function hands out is the caller's to release with `aioime_secret_string_free`. The calls block on the
// keyring's answer; the core calls its store from its request work, once per process, never per keystroke.

#ifndef AIOIME_SECRET_H
#define AIOIME_SECRET_H

/// Keeps `secret` under (service, account), replacing any item there, with its label and attributes.
int aioime_secret_write(const char *service, const char *account, const char *secret, const char *label,
                        const char *comment, const char *ending, const char *saved, char **error_out);

/// The secret kept under (service, account), in `secret_out`.
int aioime_secret_read(const char *service, const char *account, char **secret_out, char **error_out);

/// Removes the item under (service, account) (1: there was none).
int aioime_secret_clear(const char *service, const char *account, char **error_out);

/// One item's attributes without its secret: label, comment, ending and saved as strings, and the
/// created/modified stamps (kept as attributes by the write, the keyring's own being unreliable to read
/// back through libsecret) as Unix seconds (-1: an item that doesn't carry them).
int aioime_secret_attributes(const char *service, const char *account, char **label_out, char **comment_out,
                             char **ending_out, char **saved_out, long long *created_out,
                             long long *modified_out, char **error_out);

/// Every account that has an item under `service`, joined by newlines, in `joined_out` ("" when none).
int aioime_secret_accounts(const char *service, char **joined_out, char **error_out);

void aioime_secret_string_free(char *string);

#endif
