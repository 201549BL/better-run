#ifndef BETTER_RUN_RUNE_BRIDGE_H
#define BETTER_RUN_RUNE_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

typedef void (*BetterRunRuneActionHandler)(const uint8_t * _Nullable json, size_t length);

// Ownership of the retained UIView passes to UIKit via Unmanaged.takeRetainedValue().
void * _Nullable better_run_rune_create_view(void);
void better_run_rune_set_snapshot(const uint8_t * _Nullable json, size_t length);
void better_run_rune_set_action_handler(BetterRunRuneActionHandler _Nullable handler);

void rune_ios_view_wake(void * _Nonnull view);
void rune_ios_view_pause(void * _Nonnull view);
void rune_ios_view_resume(void * _Nonnull view);

#endif
