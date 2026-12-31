// The board's colour LED, which the second core drives (docs/30, chapter 5). Nothing here waits
// for it.
#pragma once

#include "status.h"

void display_start(void);

// What to show from now on.
void display_show(const status_t *status);

// The main loop came round. The LED beats only while it does, so one that doesn't tells that
// either core has stopped.
void display_beat(void);
