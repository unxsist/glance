#ifndef GLANCE_CGLANCEWIN_H
#define GLANCE_CGLANCEWIN_H

// Windows calls that are COM, WinRT or SSPI, written in C so that the SDK's
// own headers declare the interfaces (Swift's WinSDK module has none of
// them). This header uses plain C types only, because the SDK headers do
// not import next to Swift's WinSDK module. Strings are UTF-16 as
// `unsigned short`. On other systems it declares nothing.
#ifdef _WIN32

#ifdef __cplusplus
extern "C" {
#endif

// MARK: Audio (Core Audio endpoint volume)

/// The default output (`capture` 0) or input (`capture` 1) device's level
/// (0...1) and mute. Returns 0, or a negative HRESULT when there is no such
/// device or it cannot be read.
int glance_audio_read(int capture, float *level, int *muted);

/// Sets that device's mute: 1 on, 0 off, -1 toggles. Writes the new state
/// to `now_muted` when it is not null. Returns 0 or a negative HRESULT.
int glance_audio_set_mute(int capture, int mute, int *now_muted);

// MARK: Displays

/// Changes the brightness of every display Windows can dim (a laptop's
/// panel; external monitors that take DDC/CI) by `delta_percent`. Returns
/// how many changed, 0 when none could; writes the new level (0...100) to
/// `now_percent` when it is not null (-1 when none changed).
int glance_brightness_change(int delta_percent, int *now_percent);

// MARK: The sandbox (low integrity in a job object)

/// Sets the mandatory integrity label of a file or folder: `level` 0 low,
/// 1 medium; `policy` bits 1 no-write-up, 2 no-read-up, 4 no-execute-up;
/// `inherit` 1 for a folder whose contents take the label too, 2 for one
/// whose contents take it while the folder itself only refuses writes.
/// The label goes before any inherited from above, so it is the one that
/// counts. Returns 0 or a Win32 error.
int glance_set_label(const unsigned short *path, int level, int policy, int inherit);

/// Denies the user "delete child" on a folder (once). In a folder labelled
/// low that right would let a low-integrity program delete or replace a
/// file labelled medium in it; without it a file can only be deleted
/// through its own rights, which its label keeps from low integrity.
int glance_deny_delete_child(const unsigned short *folder);

typedef struct glance_confine_limits {
    /// Committed memory of everything it runs together; 0: no limit.
    unsigned long long memory_bytes;
    /// Share of the computer's processors, 1...99; 0: no limit.
    int cpu_percent;
    /// Processes at once; 0: no limit.
    int max_processes;
} glance_confine_limits;

/// Starts `command_line` (`application` may be null) at low integrity in a
/// job object of its own, with this process's standard handles and
/// environment, in `directory`, and waits until it ends or the process
/// `watch_pid` (0: none) ends first. Then everything it started is ended.
/// Returns 0 when it ran to its end (its exit code in `exit_code`), 1 when
/// the watched process ended first, -1 when it could not start (`error`
/// says why).
int glance_confine_run(const unsigned short *application, const unsigned short *command_line, const unsigned short *directory,
                       const glance_confine_limits *limits, unsigned long watch_pid, unsigned long *exit_code, char *error,
                       int error_capacity);

/// This process's integrity level (4096 low, 8192 medium, 12288 high), or -1.
int glance_integrity_level(void);

/// 1 when this process already runs in a sandbox (below medium integrity,
/// a restricted token or an AppContainer), where it cannot make another.
int glance_already_confined(void);

// MARK: The session

/// 1 when this Windows session's screen is locked, 0 when not, -1 when
/// Windows does not say.
int glance_session_locked(void);

/// Milliseconds since the last keyboard or mouse input in this session.
unsigned long glance_idle_milliseconds(void);

/// Plays a WAV file to its end; 0 when it played.
int glance_play_wav(const unsigned short *path);

// MARK: TLS (SChannel)

typedef struct glance_tls glance_tls;

/// How a TLS call ended.
enum {
    GLANCE_TLS_OK = 0,
    /// The handshake failed; `error` has Windows' words.
    GLANCE_TLS_HANDSHAKE = 1,
    /// No answer within the time given.
    GLANCE_TLS_TIMEOUT = 2,
    /// The other side closed the connection.
    GLANCE_TLS_CLOSED = 3,
    /// Anything else; `error` says what.
    GLANCE_TLS_FAILED = 4,
};

/// Runs a TLS client handshake on `socket`, a connected TCP socket that the
/// connection takes over (it is closed by `glance_tls_close`, also when the
/// handshake fails). No authority is consulted: the caller checks the
/// certificate that `glance_tls_peer_certificate` returns before it sends
/// anything. TLS 1.2 is the least accepted; `allow_tls13` 0 also makes it
/// the most. `server_name` (may be null) goes out as the server name.
/// Returns null and sets `*result` and `error` when it fails.
glance_tls *glance_tls_connect(unsigned long long socket, const unsigned short *server_name, int allow_tls13, int timeout_ms,
                               int *result, char *error, int error_capacity);

/// The DER bytes of the certificate the server showed. Returns the length,
/// 0 when it showed none, or minus the length needed when `capacity` is too
/// small.
int glance_tls_peer_certificate(glance_tls *tls, unsigned char *der, int capacity);

/// The protocol the handshake settled on: 12 or 13 (TLS 1.2, 1.3), 0 when unknown.
int glance_tls_version(glance_tls *tls);

/// Up to `capacity` bytes, waiting at most `timeout_ms`. Returns the count
/// (> 0), 0 when nothing came in time, or minus a `GLANCE_TLS_` result.
int glance_tls_read(glance_tls *tls, unsigned char *buffer, int capacity, int timeout_ms);

/// Writes all of `bytes` within `timeout_ms`. Returns a `GLANCE_TLS_` result.
int glance_tls_write(glance_tls *tls, const unsigned char *bytes, int length, int timeout_ms);

/// Windows' words for the last failure.
const char *glance_tls_last_error(glance_tls *tls);

/// Says goodbye (once, without waiting), closes the socket and frees `tls`.
void glance_tls_close(glance_tls *tls);

// MARK: Media sessions (Windows' media controls)

/// One app that shows in Windows' media controls.
typedef struct glance_media_session {
    unsigned short app[256];
    unsigned short title[512];
    unsigned short artist[512];
    unsigned short album[512];
    /// GlobalSystemMediaTransportControlsSessionPlaybackStatus: 0 closed,
    /// 1 opened, 2 changing, 3 stopped, 4 playing, 5 paused.
    int status;
    /// 0 when the app does not say.
    double rate;
    /// Times in 100 ns ticks; `updated` is a FILETIME (UTC, 0 when unknown).
    long long start, end, position, updated;
    int can_play, can_pause, can_toggle, can_stop, can_next, can_previous, can_seek;
    int has_thumbnail;
} glance_media_session;

/// Every session, up to `capacity`. Returns the count, or a negative HRESULT
/// when Windows' media controls cannot be reached.
int glance_media_sessions(glance_media_session *sessions, int capacity, int timeout_ms);

/// The cover of the `occurrence`th session (from 0) of app `app`, as the
/// app gave it (usually PNG or JPEG). Returns the byte count, 0 when there
/// is none, minus the bytes needed when `capacity` is too small (up to a
/// cap), or a negative HRESULT below that.
int glance_media_thumbnail(const unsigned short *app, int occurrence, unsigned char *buffer, int capacity, int timeout_ms);

/// Commands for `glance_media_control`.
enum {
    GLANCE_MEDIA_PLAY = 1,
    GLANCE_MEDIA_PAUSE = 2,
    GLANCE_MEDIA_TOGGLE = 3,
    GLANCE_MEDIA_STOP = 4,
    GLANCE_MEDIA_NEXT = 5,
    GLANCE_MEDIA_PREVIOUS = 6,
    /// To `position` (100 ns ticks).
    GLANCE_MEDIA_SEEK = 7,
};

/// Sends a command to that session. Returns 1 when the app accepted it, 0
/// when it refused, or a negative HRESULT.
int glance_media_control(const unsigned short *app, int occurrence, int command, long long position, int timeout_ms);

#ifdef __cplusplus
}
#endif

#endif
#endif
