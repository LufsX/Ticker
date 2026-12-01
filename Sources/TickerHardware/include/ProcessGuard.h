#pragma once

#include <stdbool.h>
#include <stdint.h>

bool ticker_process_alive(int32_t pid, uint64_t start);
bool ticker_process_protected(int32_t pid, uint64_t start);
// Returns zero on success or a POSIX error number.
int ticker_process_signal(int32_t pid, uint64_t start, bool force);
