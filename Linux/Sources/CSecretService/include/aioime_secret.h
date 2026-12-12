// The Linux shell's secret store, in C: libsecret's synchronous calls behind fixed signatures (its own
// entry points are variadic, which Swift cannot call), for `SecretServiceStore.swift` to put behind the
// core's `SecretStore` closures. Items are the core's API keys: one per (service, account), with the
// item's comment (the host a key is bound to), its ending and its save time carried as attributes, as the
// Mac's keychain items carry them in theirs.
//
// Every function returns 0 when it did its work (for a read or an attribute lookup: the item is there),
// 1 when there is no such item, 2 when the item is there but its keyring is locked, and -1 on another
// error, with a message in `error_out` for 2 and -1. Every string a
// function hands out is the caller's to release with `aioime_secret_string_free`. The calls block on the
// keyring's answer; the core calls its store from its request work, once per process, never per keystroke.

#ifndef AIOIME_SECRET_H
#define AIOIME_SECRET_H

/// Keeps `secret` under (service, account), replacing any item there, with its label and attributes
/// (a NULL comment/ending/saved leaves that attribute off the item). The replacement is stored
/// before the old item is deleted. A failure before the store leaves the old key in place; a
/// failure after it (the verification search, the cleanup, a restore) is reported in words that
/// say which key is actually in effect, never as a save that simply didn't happen. Concurrent
/// writers of one account are narrowed to last-in-`newest_item`-order wins (see the .c file);
/// the Secret Service offers no transaction to close that window entirely.
int aioime_secret_write(const char *service, const char *account, const char *secret, const char *label,
                        const char *comment, const char *ending, const char *saved, char **error_out);

/// `aioime_secret_write` that never prompts: where no unlocked default
/// collection exists it fails without asking the keyring to create or
/// unlock one. For background keeps (the week stats' salt), which happen
/// behind typing and must not steal its focus; a user's own save uses
/// `aioime_secret_write`, where the prompt is theirs to answer.
int aioime_secret_write_no_prompt(const char *service, const char *account, const char *secret,
                                  const char *label, const char *comment, const char *ending,
                                  const char *saved, char **error_out);

/// The secret kept under (service, account), in `secret_out`. Never
/// prompts: no item is 1, a locked one is 2 (the key is there; it just
/// can't be read until the keyring is unlocked).
int aioime_secret_read(const char *service, const char *account, char **secret_out, char **error_out);

/// Removes the item under (service, account) (1: there was none).
int aioime_secret_clear(const char *service, const char *account, char **error_out);

/// One item's attributes without its secret: label, comment, ending and saved as strings (NULL
/// for one the item doesn't carry — absent is not empty), and the
/// created/modified stamps (kept as attributes by the write, the keyring's own being unreliable to read
/// back through libsecret) as Unix seconds (-1: an item that doesn't carry them).
int aioime_secret_attributes(const char *service, const char *account, char **label_out, char **comment_out,
                             char **ending_out, char **saved_out, long long *created_out,
                             long long *modified_out, char **error_out);

/// Every account that has an item under `service`, joined by newlines, in `joined_out` ("" when none).
int aioime_secret_accounts(const char *service, char **joined_out, char **error_out);

void aioime_secret_string_free(char *string);

#endif
