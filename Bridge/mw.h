#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
bool mw_set_archive_reader(int32_t (*reader)(const char *, uint8_t *));

// One private in-process engine per account. All operations on a handle are serial.
void *mw_start(const char *absolute_root);
// Non-null source must be a DATA_ADD dispatch source. Retained by the worker.
void *mw_start_waking(const char *absolute_root, void *source);
void mw_send(void *account, const char *json);
char *mw_poll(void *account);
void mw_free(char *json);
void mw_stop(void *account);
// Consumes a handle after a user-initiated RemoveAccount and its AccountRemoved
// acknowledgement. Returns false if local cleanup was refused or incomplete.
bool mw_remove_account(void *account);
unsigned char *mw_frame(void *account, bool local, size_t *width, size_t *height);
void mw_free_frame(unsigned char *bytes, size_t width, size_t height);
// Both decoders return 48 kHz mono floats, or NULL with count zero on
// failure. Release with mw_free_voice using the exact returned sample count.
float *mw_decode_voice(const char *path, size_t *count);
// The caller retains the encoded Ogg/Opus bytes for the duration of this call.
float *mw_decode_voice_bytes(const uint8_t *bytes, size_t length, size_t *count);
void mw_free_voice(float *samples, size_t count);
char *mw_copy_line(const char *json); // Release with mw_free.

// Lock operations run on a worker queue. The verifier is released by mw_free.
char *mw_lock_create(const char *password);
bool mw_lock_verify(const char *verifier, const char *password);
unsigned long long mw_lock_wait(unsigned failures);
bool mw_update_enabled(void);
void mw_update_start(void);
bool mw_update_ready(void);
char *mw_update_fetch(bool download); // Release with mw_free.
bool mw_update_install(void);
unsigned char *mw_peer_frame(void *account, const char *sender, size_t *width, size_t *height);
// Submit on the serial engine queue. Wait exactly once off that queue.
// A ticket owns its own channel and never retains the account handle.
void *mw_phone_submit(void *account, const char *json);
char *mw_phone_wait(void *ticket); // Release reply with mw_free.
