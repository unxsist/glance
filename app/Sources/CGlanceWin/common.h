// Shared by the C files of CGlanceWin; not part of its public header.
#ifndef GLANCE_CGLANCEWIN_COMMON_H
#define GLANCE_CGLANCEWIN_COMMON_H
#ifdef _WIN32

/// Joins this thread to COM's multithreaded apartment once. Swift's
/// threads come and go from a pool and never join an apartment of their
/// own, so the first COM call on each one does it here. A thread that is
/// already in a single-threaded apartment keeps it.
void glance_com_enter(void);

#endif
#endif
