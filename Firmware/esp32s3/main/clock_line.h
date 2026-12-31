// The first line is also the clock of the I2C bus. While the board itself moves that, it isn't a
// change of the line's.
#pragma once

// When it does so. Cheap when that isn't the first time.
void clock_line_ignore(void);
// After a transfer, or anything else.
void clock_line_watch(void);
