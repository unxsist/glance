// Windows' media controls (the overlay the volume keys show): every app
// that reports what it plays there, through the WinRT class
// GlobalSystemMediaTransportControlsSessionManager, called through its C ABI.
// Asynchronous WinRT calls are waited for by polling their status, so no
// callback object is needed; every wait has a deadline.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objidl.h>
#include <roapi.h>
#include <winstring.h>
#include <windows.media.control.h>
#include <shcore.h>
#include <string.h>

#include "CGlanceWin.h"
#include "common.h"

typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSessionManagerStatics Statics;
typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSessionManager Manager;
typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSession Session;
typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSessionMediaProperties Properties;
typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSessionTimelineProperties Timeline;
typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSessionPlaybackInfo Playback;
typedef __x_ABI_CWindows_CMedia_CControl_CIGlobalSystemMediaTransportControlsSessionPlaybackControls Controls;
typedef __FIVectorView_1_Windows__CMedia__CControl__CGlobalSystemMediaTransportControlsSession SessionList;
typedef __FIAsyncOperation_1_Windows__CMedia__CControl__CGlobalSystemMediaTransportControlsSessionManager ManagerOperation;
typedef __FIAsyncOperation_1_Windows__CMedia__CControl__CGlobalSystemMediaTransportControlsSessionMediaProperties PropertiesOperation;
typedef __FIAsyncOperation_1_boolean BoolOperation;
typedef __FIReference_1_double DoubleReference;
typedef __x_ABI_CWindows_CStorage_CStreams_CIRandomAccessStreamReference StreamReference;
typedef __FIAsyncOperation_1_Windows__CStorage__CStreams__CIRandomAccessStreamWithContentType StreamOperation;
typedef __x_ABI_CWindows_CStorage_CStreams_CIRandomAccessStreamWithContentType Stream;

// The SDK declares these as extern; Glance defines its own copies.
static const IID glance_IID_Statics = {0x2050c4ee, 0x11a0, 0x57de, {0xae, 0xd7, 0xc9, 0x7c, 0x70, 0x33, 0x82, 0x45}};
static const IID glance_IID_IAsyncInfo = {0x00000036, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const IID glance_IID_IStream = {0x0000000c, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const WCHAR manager_class[] = L"Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager";

/// Covers larger than this are not read.
#define GLANCE_MAX_THUMBNAIL (8 << 20)

#define RELEASE(x) do { if (x) { (x)->lpVtbl->Release(x); (x) = NULL; } } while (0)

/// Waits for an IAsyncOperation until it is done or the deadline passes
/// (then cancels it). S_OK when it completed.
static HRESULT wait_for(IUnknown *operation, ULONGLONG deadline) {
    IAsyncInfo *info = NULL;
    HRESULT hr = operation->lpVtbl->QueryInterface(operation, &glance_IID_IAsyncInfo, (void **)&info);
    if (FAILED(hr)) return hr;
    // 0 started, 1 completed, 2 cancelled, 3 error.
    int status = 0;
    for (;;) {
        hr = info->lpVtbl->get_Status(info, (void *)&status);
        if (FAILED(hr) || status != 0) break;
        if (GetTickCount64() >= deadline) {
            info->lpVtbl->Cancel(info);
            hr = HRESULT_FROM_WIN32(ERROR_TIMEOUT);
            break;
        }
        Sleep(2);
    }
    if (SUCCEEDED(hr) && status != 1) {
        HRESULT code = E_FAIL;
        info->lpVtbl->get_ErrorCode(info, &code);
        hr = FAILED(code) ? code : E_ABORT;
    }
    info->lpVtbl->Release(info);
    return hr;
}

static void copy_string(HSTRING value, unsigned short *out, int capacity) {
    out[0] = 0;
    if (!value) return;
    UINT32 length = 0;
    const WCHAR *raw = WindowsGetStringRawBuffer(value, &length);
    if (!raw) return;
    if ((int)length >= capacity) length = (UINT32)capacity - 1;
    memcpy(out, raw, length * sizeof(WCHAR));
    out[length] = 0;
}

// MARK: The manager

static SRWLOCK manager_lock = SRWLOCK_INIT;
static Manager *cached_manager = NULL;

/// The session manager, asked for once and kept (it can be used from any thread).
static HRESULT get_manager(Manager **out, ULONGLONG deadline) {
    *out = NULL;
    AcquireSRWLockExclusive(&manager_lock);
    if (cached_manager) {
        cached_manager->lpVtbl->AddRef(cached_manager);
        *out = cached_manager;
        ReleaseSRWLockExclusive(&manager_lock);
        return S_OK;
    }
    HSTRING name = NULL;
    HRESULT hr = WindowsCreateString(manager_class, (UINT32)(sizeof(manager_class) / sizeof(WCHAR) - 1), &name);
    Statics *statics = NULL;
    if (SUCCEEDED(hr)) hr = RoGetActivationFactory(name, &glance_IID_Statics, (void **)&statics);
    WindowsDeleteString(name);
    ManagerOperation *operation = NULL;
    if (SUCCEEDED(hr)) hr = statics->lpVtbl->RequestAsync(statics, &operation);
    RELEASE(statics);
    if (SUCCEEDED(hr)) hr = wait_for((IUnknown *)operation, deadline);
    Manager *manager = NULL;
    if (SUCCEEDED(hr)) hr = operation->lpVtbl->GetResults(operation, &manager);
    RELEASE(operation);
    if (SUCCEEDED(hr) && manager) {
        cached_manager = manager;
        manager->lpVtbl->AddRef(manager);
        *out = manager;
    } else if (SUCCEEDED(hr)) {
        hr = E_POINTER;
    }
    ReleaseSRWLockExclusive(&manager_lock);
    return hr;
}

/// Forgets the manager after a call through it failed (the media service restarted).
static void drop_manager(void) {
    AcquireSRWLockExclusive(&manager_lock);
    RELEASE(cached_manager);
    ReleaseSRWLockExclusive(&manager_lock);
}

static HRESULT list_sessions(SessionList **out, ULONGLONG deadline) {
    glance_com_enter();
    Manager *manager = NULL;
    HRESULT hr = get_manager(&manager, deadline);
    if (FAILED(hr)) return hr;
    hr = manager->lpVtbl->GetSessions(manager, out);
    manager->lpVtbl->Release(manager);
    if (FAILED(hr)) drop_manager();
    return hr;
}

/// The `occurrence`th session of app `app`, or null.
static Session *find_session(SessionList *list, const unsigned short *app, int occurrence) {
    UINT32 count = 0;
    if (FAILED(list->lpVtbl->get_Size(list, &count))) return NULL;
    int seen = 0;
    for (UINT32 i = 0; i < count; i++) {
        Session *session = NULL;
        if (FAILED(list->lpVtbl->GetAt(list, i, &session)) || !session) continue;
        HSTRING id = NULL;
        unsigned short name[256];
        session->lpVtbl->get_SourceAppUserModelId(session, &id);
        copy_string(id, name, 256);
        WindowsDeleteString(id);
        if (wcscmp((const wchar_t *)name, (const wchar_t *)app) == 0 && seen++ == occurrence) return session;
        session->lpVtbl->Release(session);
    }
    return NULL;
}

// MARK: Reading

/// What one session says. Parts it cannot read stay empty.
static void read_session(Session *session, glance_media_session *out, ULONGLONG deadline) {
    memset(out, 0, sizeof(*out));
    HSTRING text = NULL;
    if (SUCCEEDED(session->lpVtbl->get_SourceAppUserModelId(session, &text))) copy_string(text, out->app, 256);
    WindowsDeleteString(text);
    text = NULL;

    PropertiesOperation *operation = NULL;
    Properties *properties = NULL;
    if (SUCCEEDED(session->lpVtbl->TryGetMediaPropertiesAsync(session, &operation)) && SUCCEEDED(wait_for((IUnknown *)operation, deadline))) {
        operation->lpVtbl->GetResults(operation, &properties);
    }
    RELEASE(operation);
    if (properties) {
        if (SUCCEEDED(properties->lpVtbl->get_Title(properties, &text))) copy_string(text, out->title, 512);
        WindowsDeleteString(text);
        text = NULL;
        if (SUCCEEDED(properties->lpVtbl->get_Artist(properties, &text))) copy_string(text, out->artist, 512);
        WindowsDeleteString(text);
        text = NULL;
        if (SUCCEEDED(properties->lpVtbl->get_AlbumTitle(properties, &text))) copy_string(text, out->album, 512);
        WindowsDeleteString(text);
        text = NULL;
        StreamReference *thumbnail = NULL;
        if (SUCCEEDED(properties->lpVtbl->get_Thumbnail(properties, &thumbnail)) && thumbnail) out->has_thumbnail = 1;
        RELEASE(thumbnail);
        RELEASE(properties);
    }

    Timeline *timeline = NULL;
    if (SUCCEEDED(session->lpVtbl->GetTimelineProperties(session, &timeline)) && timeline) {
        __x_ABI_CWindows_CFoundation_CTimeSpan span;
        __x_ABI_CWindows_CFoundation_CDateTime when;
        if (SUCCEEDED(timeline->lpVtbl->get_StartTime(timeline, &span))) out->start = span.Duration;
        if (SUCCEEDED(timeline->lpVtbl->get_EndTime(timeline, &span))) out->end = span.Duration;
        if (SUCCEEDED(timeline->lpVtbl->get_Position(timeline, &span))) out->position = span.Duration;
        if (SUCCEEDED(timeline->lpVtbl->get_LastUpdatedTime(timeline, &when))) out->updated = when.UniversalTime;
        RELEASE(timeline);
    }

    Playback *playback = NULL;
    if (SUCCEEDED(session->lpVtbl->GetPlaybackInfo(session, &playback)) && playback) {
        __x_ABI_CWindows_CMedia_CControl_CGlobalSystemMediaTransportControlsSessionPlaybackStatus status;
        if (SUCCEEDED(playback->lpVtbl->get_PlaybackStatus(playback, &status))) out->status = (int)status;
        DoubleReference *rate = NULL;
        if (SUCCEEDED(playback->lpVtbl->get_PlaybackRate(playback, &rate)) && rate) {
            DOUBLE value = 0;
            if (SUCCEEDED(rate->lpVtbl->get_Value(rate, &value))) out->rate = value;
        }
        RELEASE(rate);
        Controls *controls = NULL;
        if (SUCCEEDED(playback->lpVtbl->get_Controls(playback, &controls)) && controls) {
            boolean b = 0;
            if (SUCCEEDED(controls->lpVtbl->get_IsPlayEnabled(controls, &b))) out->can_play = b;
            if (SUCCEEDED(controls->lpVtbl->get_IsPauseEnabled(controls, &b))) out->can_pause = b;
            if (SUCCEEDED(controls->lpVtbl->get_IsPlayPauseToggleEnabled(controls, &b))) out->can_toggle = b;
            if (SUCCEEDED(controls->lpVtbl->get_IsStopEnabled(controls, &b))) out->can_stop = b;
            if (SUCCEEDED(controls->lpVtbl->get_IsNextEnabled(controls, &b))) out->can_next = b;
            if (SUCCEEDED(controls->lpVtbl->get_IsPreviousEnabled(controls, &b))) out->can_previous = b;
            if (SUCCEEDED(controls->lpVtbl->get_IsPlaybackPositionEnabled(controls, &b))) out->can_seek = b;
        }
        RELEASE(controls);
        RELEASE(playback);
    }
}

int glance_media_sessions(glance_media_session *sessions, int capacity, int timeout_ms) {
    ULONGLONG deadline = GetTickCount64() + (ULONGLONG)(timeout_ms > 0 ? timeout_ms : 1);
    SessionList *list = NULL;
    HRESULT hr = list_sessions(&list, deadline);
    if (FAILED(hr)) return hr < 0 ? (int)hr : -1;
    UINT32 count = 0;
    list->lpVtbl->get_Size(list, &count);
    int filled = 0;
    for (UINT32 i = 0; i < count && filled < capacity; i++) {
        Session *session = NULL;
        if (FAILED(list->lpVtbl->GetAt(list, i, &session)) || !session) continue;
        read_session(session, &sessions[filled++], deadline);
        session->lpVtbl->Release(session);
    }
    list->lpVtbl->Release(list);
    return filled;
}

int glance_media_thumbnail(const unsigned short *app, int occurrence, unsigned char *buffer, int capacity, int timeout_ms) {
    ULONGLONG deadline = GetTickCount64() + (ULONGLONG)(timeout_ms > 0 ? timeout_ms : 1);
    SessionList *list = NULL;
    HRESULT hr = list_sessions(&list, deadline);
    if (FAILED(hr)) return hr < 0 ? (int)hr : -1;
    Session *session = find_session(list, app, occurrence);
    list->lpVtbl->Release(list);
    if (!session) return 0;

    PropertiesOperation *operation = NULL;
    Properties *properties = NULL;
    hr = session->lpVtbl->TryGetMediaPropertiesAsync(session, &operation);
    if (SUCCEEDED(hr)) hr = wait_for((IUnknown *)operation, deadline);
    if (SUCCEEDED(hr)) hr = operation->lpVtbl->GetResults(operation, &properties);
    RELEASE(operation);
    session->lpVtbl->Release(session);
    StreamReference *reference = NULL;
    if (SUCCEEDED(hr) && properties) hr = properties->lpVtbl->get_Thumbnail(properties, &reference);
    RELEASE(properties);
    if (FAILED(hr) || !reference) return FAILED(hr) ? (int)hr : 0;

    StreamOperation *opening = NULL;
    Stream *stream = NULL;
    hr = reference->lpVtbl->OpenReadAsync(reference, &opening);
    if (SUCCEEDED(hr)) hr = wait_for((IUnknown *)opening, deadline);
    if (SUCCEEDED(hr)) hr = opening->lpVtbl->GetResults(opening, &stream);
    RELEASE(opening);
    RELEASE(reference);
    IStream *bytes = NULL;
    if (SUCCEEDED(hr) && stream) hr = CreateStreamOverRandomAccessStream((IUnknown *)stream, &glance_IID_IStream, (void **)&bytes);
    RELEASE(stream);
    if (FAILED(hr) || !bytes) return FAILED(hr) ? (int)hr : 0;

    // Read to the end, or until the buffer (and the cap) is full.
    int total = 0;
    for (;;) {
        unsigned char chunk[16384];
        ULONG got = 0;
        hr = bytes->lpVtbl->Read(bytes, chunk, sizeof(chunk), &got);
        if (FAILED(hr) || got == 0) break;
        if (total + (int)got > GLANCE_MAX_THUMBNAIL) {
            total = -1;
            break;
        }
        if (total + (int)got <= capacity) memcpy(buffer + total, chunk, got);
        total += (int)got;
        if (hr == S_FALSE) break;
    }
    bytes->lpVtbl->Release(bytes);
    if (total < 0) return 0;
    if (total > capacity) return -total;
    return total;
}

// MARK: Controls

int glance_media_control(const unsigned short *app, int occurrence, int command, long long position, int timeout_ms) {
    ULONGLONG deadline = GetTickCount64() + (ULONGLONG)(timeout_ms > 0 ? timeout_ms : 1);
    SessionList *list = NULL;
    HRESULT hr = list_sessions(&list, deadline);
    if (FAILED(hr)) return hr < 0 ? (int)hr : -1;
    Session *session = find_session(list, app, occurrence);
    list->lpVtbl->Release(list);
    if (!session) return (int)HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
    BoolOperation *operation = NULL;
    switch (command) {
    case GLANCE_MEDIA_PLAY: hr = session->lpVtbl->TryPlayAsync(session, &operation); break;
    case GLANCE_MEDIA_PAUSE: hr = session->lpVtbl->TryPauseAsync(session, &operation); break;
    case GLANCE_MEDIA_TOGGLE: hr = session->lpVtbl->TryTogglePlayPauseAsync(session, &operation); break;
    case GLANCE_MEDIA_STOP: hr = session->lpVtbl->TryStopAsync(session, &operation); break;
    case GLANCE_MEDIA_NEXT: hr = session->lpVtbl->TrySkipNextAsync(session, &operation); break;
    case GLANCE_MEDIA_PREVIOUS: hr = session->lpVtbl->TrySkipPreviousAsync(session, &operation); break;
    case GLANCE_MEDIA_SEEK: hr = session->lpVtbl->TryChangePlaybackPositionAsync(session, position, &operation); break;
    default: hr = E_INVALIDARG; break;
    }
    session->lpVtbl->Release(session);
    if (SUCCEEDED(hr)) hr = wait_for((IUnknown *)operation, deadline);
    boolean accepted = 0;
    if (SUCCEEDED(hr)) hr = operation->lpVtbl->GetResults(operation, &accepted);
    RELEASE(operation);
    if (FAILED(hr)) return (int)hr;
    return accepted ? 1 : 0;
}

#endif
