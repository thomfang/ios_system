#ifndef DASH_IOS_SYSTEM_PREFIX_H
#define DASH_IOS_SYSTEM_PREFIX_H

// Import SDK declarations before ios_error.h remaps process and stdio APIs.
#include <stdlib.h>
#include <wchar.h>
#include <wctype.h>

#include "../../ios_error.h"

// Xcode 26 exposes strchrnul only on iOS 18.4+, while dash provides a
// compatible fallback for older deployment targets.
#undef HAVE_STRCHRNUL

// The embedded shell cannot create an OS process. ios_fork allocates the
// ios_system child context used by the following ios_execv/ios_waitpid calls.
#define vfork ios_fork

#endif
