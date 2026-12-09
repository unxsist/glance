// The Windows sandbox for code nobody has approved yet: a low-integrity
// token (it can read what the user can, write only where a folder is
// labelled low, and cannot touch other processes or send input to their
// windows) inside a job object (nothing it starts outlives it, no
// clipboard, memory, process and CPU limits), on a desktop of its own.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#include <stdio.h>
#include <string.h>

#include "CGlanceWin.h"
#include "common.h"

static void say(char *error, int capacity, const char *what, DWORD code) {
    if (!error || capacity <= 0) return;
    char words[256] = {0};
    FormatMessageA(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, code, 0, words, sizeof(words) - 1, NULL);
    size_t n = strlen(words);
    while (n > 0 && (words[n - 1] == '\r' || words[n - 1] == '\n' || words[n - 1] == '.')) words[--n] = 0;
    snprintf(error, (size_t)capacity, "%s: %s", what, n ? words : "failed");
}

int glance_set_label(const unsigned short *path, int level, int policy, int inherit) {
    PSID sid = NULL;
    if (!ConvertStringSidToSidW(level == 0 ? L"S-1-16-4096" : L"S-1-16-8192", &sid)) return (int)GetLastError();
    // Room for two labels: a folder whose contents are hidden but which
    // stays readable itself has one for itself and one for its contents.
    DWORD size = sizeof(ACL) + 2 * (sizeof(SYSTEM_MANDATORY_LABEL_ACE) + GetLengthSid(sid));
    PACL sacl = (PACL)LocalAlloc(LPTR, size);
    DWORD result = ERROR_OUTOFMEMORY;
    if (sacl && InitializeAcl(sacl, size, ACL_REVISION)) {
        DWORD mask = 0;
        if (policy & 1) mask |= SYSTEM_MANDATORY_LABEL_NO_WRITE_UP;
        if (policy & 2) mask |= SYSTEM_MANDATORY_LABEL_NO_READ_UP;
        if (policy & 4) mask |= SYSTEM_MANDATORY_LABEL_NO_EXECUTE_UP;
        BOOL ok;
        if (inherit == 2) {
            ok = AddMandatoryAce(sacl, ACL_REVISION, 0, SYSTEM_MANDATORY_LABEL_NO_WRITE_UP, sid) &&
                 AddMandatoryAce(sacl, ACL_REVISION, OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE | INHERIT_ONLY_ACE, mask, sid);
        } else {
            ok = AddMandatoryAce(sacl, ACL_REVISION, inherit ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : 0, mask, sid);
        }
        // Not protected (that would need the security privilege): labels
        // inherited from above stay, after this one, and the first counts.
        result = ok ? SetNamedSecurityInfoW((LPWSTR)path, SE_FILE_OBJECT, LABEL_SECURITY_INFORMATION, NULL, NULL, NULL, sacl) : GetLastError();
    }
    if (sacl) LocalFree(sacl);
    LocalFree(sid);
    return (int)result;
}

int glance_deny_delete_child(const unsigned short *folder) {
    HANDLE token = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return (int)GetLastError();
    BYTE user[256];
    DWORD size = 0;
    BOOL ok = GetTokenInformation(token, TokenUser, user, sizeof(user), &size);
    CloseHandle(token);
    if (!ok) return (int)GetLastError();
    PSID sid = ((TOKEN_USER *)user)->User.Sid;
    PACL dacl = NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    DWORD result = GetNamedSecurityInfoW((LPCWSTR)folder, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, &dacl, NULL, &sd);
    if (result != ERROR_SUCCESS) return (int)result;
    // Already there from an earlier run?
    for (DWORD i = 0; dacl && i < dacl->AceCount; i++) {
        ACE_HEADER *ace = NULL;
        if (!GetAce(dacl, i, (LPVOID *)&ace) || ace->AceType != ACCESS_DENIED_ACE_TYPE) continue;
        ACCESS_DENIED_ACE *deny = (ACCESS_DENIED_ACE *)ace;
        if ((deny->Mask & FILE_DELETE_CHILD) && !(ace->AceFlags & INHERIT_ONLY_ACE) && EqualSid((PSID)&deny->SidStart, sid)) {
            LocalFree(sd);
            return 0;
        }
    }
    EXPLICIT_ACCESS_W entry;
    memset(&entry, 0, sizeof(entry));
    entry.grfAccessPermissions = FILE_DELETE_CHILD;
    entry.grfAccessMode = DENY_ACCESS;
    entry.grfInheritance = NO_INHERITANCE;
    entry.Trustee.TrusteeForm = TRUSTEE_IS_SID;
    entry.Trustee.TrusteeType = TRUSTEE_IS_USER;
    entry.Trustee.ptstrName = (LPWSTR)sid;
    PACL updated = NULL;
    result = SetEntriesInAclW(1, &entry, dacl, &updated);
    if (result == ERROR_SUCCESS) {
        result = SetNamedSecurityInfoW((LPWSTR)folder, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, updated, NULL);
        LocalFree(updated);
    }
    LocalFree(sd);
    return (int)result;
}

/// This process's token, restricted: no privileges but bypassing traverse
/// checks, Administrators deny-only, and low integrity.
static HANDLE low_token(char *error, int capacity) {
    HANDLE own = NULL, restricted = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_ADJUST_DEFAULT | TOKEN_ASSIGN_PRIMARY, &own)) {
        say(error, capacity, "token", GetLastError());
        return NULL;
    }
    PSID admins = NULL;
    ConvertStringSidToSidW(L"S-1-5-32-544", &admins);
    SID_AND_ATTRIBUTES disable = {admins, 0};
    BOOL ok = CreateRestrictedToken(own, DISABLE_MAX_PRIVILEGE, admins ? 1 : 0, admins ? &disable : NULL, 0, NULL, 0, NULL, &restricted);
    DWORD code = GetLastError();
    CloseHandle(own);
    if (admins) LocalFree(admins);
    if (!ok) {
        say(error, capacity, "restricted token", code);
        return NULL;
    }
    // An elevated token names Administrators as the owner of what it
    // makes and in its default DACL; deny-only, that group would leave the
    // child unable to use its own objects. The user takes both places.
    BYTE user[256];
    DWORD size = 0;
    if (GetTokenInformation(restricted, TokenUser, user, sizeof(user), &size)) {
        PSID sid = ((TOKEN_USER *)user)->User.Sid;
        TOKEN_OWNER owner = {sid};
        SetTokenInformation(restricted, TokenOwner, &owner, sizeof(owner));
        PSID system = NULL;
        ConvertStringSidToSidW(L"S-1-5-18", &system);
        DWORD length = sizeof(ACL) + 2 * sizeof(ACCESS_ALLOWED_ACE) + GetLengthSid(sid) + (system ? GetLengthSid(system) : 0);
        PACL dacl = (PACL)LocalAlloc(LPTR, length);
        if (dacl && InitializeAcl(dacl, length, ACL_REVISION) && AddAccessAllowedAce(dacl, ACL_REVISION, GENERIC_ALL, sid) &&
            (!system || AddAccessAllowedAce(dacl, ACL_REVISION, GENERIC_ALL, system))) {
            TOKEN_DEFAULT_DACL fallback = {dacl};
            SetTokenInformation(restricted, TokenDefaultDacl, &fallback, sizeof(fallback));
        }
        if (dacl) LocalFree(dacl);
        if (system) LocalFree(system);
    }
    PSID low = NULL;
    ConvertStringSidToSidW(L"S-1-16-4096", &low);
    TOKEN_MANDATORY_LABEL label;
    label.Label.Attributes = SE_GROUP_INTEGRITY;
    label.Label.Sid = low;
    ok = low && SetTokenInformation(restricted, TokenIntegrityLevel, &label, sizeof(label) + GetLengthSid(low));
    code = GetLastError();
    if (low) LocalFree(low);
    if (!ok) {
        say(error, capacity, "low integrity", code);
        CloseHandle(restricted);
        return NULL;
    }
    return restricted;
}

static HANDLE limited_job(const glance_confine_limits *limits, char *error, int capacity) {
    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (!job) {
        say(error, capacity, "job", GetLastError());
        return NULL;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION extended;
    memset(&extended, 0, sizeof(extended));
    DWORD flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    if (limits && limits->memory_bytes) {
        flags |= JOB_OBJECT_LIMIT_JOB_MEMORY;
        extended.JobMemoryLimit = (SIZE_T)limits->memory_bytes;
    }
    if (limits && limits->max_processes > 0) {
        flags |= JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
        extended.BasicLimitInformation.ActiveProcessLimit = (DWORD)limits->max_processes;
    }
    extended.BasicLimitInformation.LimitFlags = flags;
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &extended, sizeof(extended))) {
        say(error, capacity, "job limits", GetLastError());
        CloseHandle(job);
        return NULL;
    }
    // No clipboard, no other processes' windows or atoms, no desktop or
    // display changes, no logging off.
    JOBOBJECT_BASIC_UI_RESTRICTIONS ui;
    ui.UIRestrictionsClass = JOB_OBJECT_UILIMIT_DESKTOP | JOB_OBJECT_UILIMIT_DISPLAYSETTINGS | JOB_OBJECT_UILIMIT_EXITWINDOWS |
                             JOB_OBJECT_UILIMIT_GLOBALATOMS | JOB_OBJECT_UILIMIT_HANDLES | JOB_OBJECT_UILIMIT_READCLIPBOARD |
                             JOB_OBJECT_UILIMIT_SYSTEMPARAMETERS | JOB_OBJECT_UILIMIT_WRITECLIPBOARD;
    if (!SetInformationJobObject(job, JobObjectBasicUIRestrictions, &ui, sizeof(ui))) {
        say(error, capacity, "job UI limits", GetLastError());
        CloseHandle(job);
        return NULL;
    }
    if (limits && limits->cpu_percent > 0 && limits->cpu_percent < 100) {
        JOBOBJECT_CPU_RATE_CONTROL_INFORMATION rate;
        memset(&rate, 0, sizeof(rate));
        rate.ControlFlags = JOB_OBJECT_CPU_RATE_CONTROL_ENABLE | JOB_OBJECT_CPU_RATE_CONTROL_HARD_CAP;
        rate.CpuRate = (DWORD)limits->cpu_percent * 100;
        // Best effort: older systems refuse a rate on a nested job.
        SetInformationJobObject(job, JobObjectCpuRateControlInformation, &rate, sizeof(rate));
    }
    return job;
}

/// An inheritable copy of one of this process's standard handles, or null.
static HANDLE inheritable(DWORD which) {
    HANDLE h = GetStdHandle(which), copy = NULL;
    if (!h || h == INVALID_HANDLE_VALUE) return NULL;
    if (!DuplicateHandle(GetCurrentProcess(), h, GetCurrentProcess(), &copy, 0, TRUE, DUPLICATE_SAME_ACCESS)) return NULL;
    return copy;
}

// A window station and desktop of the child's own, labelled low so a
// low-integrity process may use them: it sees no window of the user's,
// cannot read their screen, and starts wherever the engine runs (in the
// signed-in session, or in a service's session where the window station
// is not open to low integrity at all). Where no window station may be
// made, a desktop of its own on the engine's; where neither, the engine's.
typedef struct {
    HWINSTA station;
    HDESK desktop;
    wchar_t name[96];
} private_desktop;

static void close_desktop(private_desktop *d) {
    if (d->desktop) CloseDesktop(d->desktop);
    if (d->station) CloseWindowStation(d->station);
    d->desktop = NULL;
    d->station = NULL;
}

static BOOL open_desktop(private_desktop *d) {
    memset(d, 0, sizeof(*d));
    HANDLE token = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return FALSE;
    BYTE buffer[256];
    DWORD size = 0;
    wchar_t *user = NULL;
    if (GetTokenInformation(token, TokenUser, buffer, sizeof(buffer), &size)) ConvertSidToStringSidW(((TOKEN_USER *)buffer)->User.Sid, &user);
    CloseHandle(token);
    if (!user) return FALSE;
    // The user and the system only; the child runs as the user.
    wchar_t sddl[256];
    _snwprintf(sddl, 256, L"D:P(A;;GA;;;%ls)(A;;GA;;;SY)S:(ML;;NW;;;LW)", user);
    LocalFree(user);
    PSECURITY_DESCRIPTOR sd = NULL;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &sd, NULL)) return FALSE;
    SECURITY_ATTRIBUTES sa = {sizeof(sa), sd, FALSE};
    wchar_t station[48];
    _snwprintf(station, 48, L"glance-sandbox-%lu-%lu", GetCurrentProcessId(), GetTickCount());
    d->station = CreateWindowStationW(station, 0, GENERIC_ALL, &sa);
    if (d->station) {
        HWINSTA original = GetProcessWindowStation();
        if (SetProcessWindowStation(d->station)) {
            d->desktop = CreateDesktopW(L"sandbox", NULL, NULL, 0, GENERIC_ALL, &sa);
            SetProcessWindowStation(original);
        }
        if (d->desktop) _snwprintf(d->name, 96, L"%ls\\sandbox", station);
    }
    if (!d->desktop) {
        // Not allowed a window station of its own (an ordinary user may not
        // make one everywhere): a desktop of its own on this one.
        close_desktop(d);
        wchar_t current[48] = {0};
        DWORD needed = 0;
        if (GetUserObjectInformationW(GetProcessWindowStation(), UOI_NAME, current, sizeof(current) - sizeof(wchar_t), &needed)) {
            d->desktop = CreateDesktopW(station, NULL, NULL, 0, GENERIC_ALL, &sa);
            if (d->desktop) _snwprintf(d->name, 96, L"%ls\\%ls", current, station);
        }
    }
    LocalFree(sd);
    if (!d->desktop) {
        close_desktop(d);
        return FALSE;
    }
    return TRUE;
}

int glance_confine_run(const unsigned short *application, const unsigned short *command_line, const unsigned short *directory,
                       const glance_confine_limits *limits, unsigned long watch_pid, unsigned long *exit_code, char *error,
                       int error_capacity) {
    if (error && error_capacity > 0) error[0] = 0;
    HANDLE token = low_token(error, error_capacity);
    if (!token) return -1;
    HANDLE job = limited_job(limits, error, error_capacity);
    if (!job) {
        CloseHandle(token);
        return -1;
    }

    // The child inherits exactly its three standard handles.
    HANDLE std[3] = {inheritable(STD_INPUT_HANDLE), inheritable(STD_OUTPUT_HANDLE), inheritable(STD_ERROR_HANDLE)};
    HANDLE list[3];
    int listed = 0;
    for (int i = 0; i < 3; i++) {
        if (std[i]) list[listed++] = std[i];
    }
    SIZE_T size = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &size);
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = (LPPROC_THREAD_ATTRIBUTE_LIST)HeapAlloc(GetProcessHeap(), 0, size);
    BOOL ready = attributes && InitializeProcThreadAttributeList(attributes, 1, 0, &size);
    if (ready && listed > 0) ready = UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, list, listed * sizeof(HANDLE), NULL, NULL);

    STARTUPINFOEXW startup;
    memset(&startup, 0, sizeof(startup));
    startup.StartupInfo.cb = sizeof(startup);
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = std[0];
    startup.StartupInfo.hStdOutput = std[1];
    startup.StartupInfo.hStdError = std[2];
    startup.lpAttributeList = ready ? attributes : NULL;
    private_desktop desktop;
    // Without one (a window station cannot be made here) it shares the engine's.
    if (open_desktop(&desktop)) startup.StartupInfo.lpDesktop = desktop.name;

    size_t length = wcslen((const wchar_t *)command_line);
    wchar_t *line = (wchar_t *)HeapAlloc(GetProcessHeap(), 0, (length + 1) * sizeof(wchar_t));
    PROCESS_INFORMATION info;
    memset(&info, 0, sizeof(info));
    BOOL started = FALSE;
    if (line && ready) {
        memcpy(line, command_line, (length + 1) * sizeof(wchar_t));
        DWORD flags = CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW;
        started = CreateProcessAsUserW(token, (LPCWSTR)application, line, NULL, NULL, listed > 0, flags, NULL, (LPCWSTR)directory,
                                       &startup.StartupInfo, &info);
        if (!started) say(error, error_capacity, "start", GetLastError());
    } else {
        say(error, error_capacity, "start", ERROR_OUTOFMEMORY);
    }
    for (int i = 0; i < 3; i++) {
        if (std[i]) CloseHandle(std[i]);
    }
    if (line) HeapFree(GetProcessHeap(), 0, line);
    if (attributes) {
        if (ready) DeleteProcThreadAttributeList(attributes);
        HeapFree(GetProcessHeap(), 0, attributes);
    }
    CloseHandle(token);
    if (!started) {
        close_desktop(&desktop);
        CloseHandle(job);
        return -1;
    }
    if (!AssignProcessToJobObject(job, info.hProcess)) {
        say(error, error_capacity, "job", GetLastError());
        TerminateProcess(info.hProcess, 1);
        CloseHandle(info.hThread);
        CloseHandle(info.hProcess);
        close_desktop(&desktop);
        CloseHandle(job);
        return -1;
    }
    ResumeThread(info.hThread);
    CloseHandle(info.hThread);

    // Until it ends, or whoever started this ends first.
    HANDLE waits[2] = {info.hProcess, NULL};
    DWORD count = 1;
    if (watch_pid) {
        waits[1] = OpenProcess(SYNCHRONIZE, FALSE, watch_pid);
        if (waits[1]) count = 2;
    }
    DWORD which = WaitForMultipleObjects(count, waits, FALSE, INFINITE);
    DWORD code = 1;
    if (which == WAIT_OBJECT_0) {
        GetExitCodeProcess(info.hProcess, &code);
    } else if (error && error_capacity > 0) {
        snprintf(error, (size_t)error_capacity, "stopped: the program that started it ended");
    }
    // Nothing it started outlives it.
    TerminateJobObject(job, code);
    if (waits[1]) CloseHandle(waits[1]);
    CloseHandle(info.hProcess);
    CloseHandle(job);
    close_desktop(&desktop);
    if (exit_code) *exit_code = code;
    return which == WAIT_OBJECT_0 ? 0 : 1;
}

int glance_integrity_level(void) {
    HANDLE token = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return -1;
    BYTE buffer[64];
    DWORD size = 0;
    int level = -1;
    if (GetTokenInformation(token, TokenIntegrityLevel, buffer, sizeof(buffer), &size)) {
        TOKEN_MANDATORY_LABEL *label = (TOKEN_MANDATORY_LABEL *)buffer;
        DWORD count = *GetSidSubAuthorityCount(label->Label.Sid);
        level = (int)*GetSidSubAuthority(label->Label.Sid, count - 1);
    }
    CloseHandle(token);
    return level;
}

int glance_already_confined(void) {
    if (glance_integrity_level() < SECURITY_MANDATORY_MEDIUM_RID) return 1;
    HANDLE token = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return 1;
    int confined = IsTokenRestricted(token) ? 1 : 0;
    DWORD container = 0, size = 0;
    if (GetTokenInformation(token, TokenIsAppContainer, &container, sizeof(container), &size) && container) confined = 1;
    CloseHandle(token);
    return confined;
}

#endif
