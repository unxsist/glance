// This Windows session: whether its screen is locked, how long since the
// last input, and a sound played from it.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <roapi.h>
#include <wtsapi32.h>
#include <mmsystem.h>

#include "CGlanceWin.h"
#include "common.h"

void glance_com_enter(void) {
    static __declspec(thread) int entered = 0;
    if (entered) return;
    entered = 1;
    // S_OK or S_FALSE join (or were already in) the MTA; RPC_E_CHANGED_MODE
    // leaves a single-threaded apartment as it is, which works too.
    (void)RoInitialize(RO_INIT_MULTITHREADED);
}

int glance_session_locked(void) {
    LPWSTR buffer = NULL;
    DWORD bytes = 0;
    if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, WTS_CURRENT_SESSION, WTSSessionInfoEx, &buffer, &bytes) || !buffer) {
        return -1;
    }
    int locked = -1;
    WTSINFOEXW *info = (WTSINFOEXW *)buffer;
    if (bytes >= sizeof(WTSINFOEXW) && info->Level == 1) {
        LONG flags = info->Data.WTSInfoExLevel1.SessionFlags;
        // Windows 7 had these two the other way round; Glance needs 10 or later.
        if (flags == WTS_SESSIONSTATE_LOCK) locked = 1;
        else if (flags == WTS_SESSIONSTATE_UNLOCK) locked = 0;
    }
    WTSFreeMemory(buffer);
    return locked;
}

unsigned long glance_idle_milliseconds(void) {
    LASTINPUTINFO info;
    info.cbSize = sizeof(info);
    if (!GetLastInputInfo(&info)) return 0;
    return GetTickCount() - info.dwTime;
}

int glance_play_wav(const unsigned short *path) {
    // SND_NODEFAULT: a file that cannot be played stays silent instead of
    // playing the system's default beep.
    return PlaySoundW((LPCWSTR)path, NULL, SND_FILENAME | SND_SYNC | SND_NODEFAULT) ? 0 : -1;
}

#endif
