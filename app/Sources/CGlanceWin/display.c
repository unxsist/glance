// The display's brightness: a laptop's own panel through WMI
// (WmiMonitorBrightness, what the brightness keys and the quick settings
// slider use), and external monitors through DDC/CI (the Monitor
// Configuration API). A monitor that supports neither is left alone.
#ifdef _WIN32
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <oleauto.h>
#include <wbemidl.h>
#include <physicalmonitorenumerationapi.h>
#include <highlevelmonitorconfigurationapi.h>
#include <stdlib.h>

#include "CGlanceWin.h"
#include "common.h"

// The SDK's copies live in wbemuuid.lib; Glance defines its own.
static const CLSID glance_CLSID_WbemLocator = {0x4590f811, 0x1d3a, 0x11d0, {0x89, 0x1f, 0x00, 0xaa, 0x00, 0x4b, 0x2e, 0x24}};
static const IID glance_IID_IWbemLocator = {0xdc12a687, 0x737f, 0x11cf, {0x88, 0x4d, 0x00, 0xaa, 0x00, 0x4b, 0x2e, 0x24}};

static int clamp_percent(int value) { return value < 0 ? 0 : value > 100 ? 100 : value; }

/// The first object a WQL query returns, or null.
static IWbemClassObject *first(IWbemServices *services, const wchar_t *query) {
    BSTR language = SysAllocString(L"WQL");
    BSTR text = SysAllocString(query);
    IEnumWbemClassObject *list = NULL;
    HRESULT hr = IWbemServices_ExecQuery(services, language, text, WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY, NULL, &list);
    SysFreeString(language);
    SysFreeString(text);
    if (FAILED(hr) || !list) return NULL;
    IWbemClassObject *object = NULL;
    ULONG got = 0;
    hr = IEnumWbemClassObject_Next(list, 5000, 1, &object, &got);
    IEnumWbemClassObject_Release(list);
    return SUCCEEDED(hr) && got == 1 ? object : NULL;
}

/// The built-in panel: 1 when it was changed, 0 when there is none.
static int panel(int delta, int *now) {
    glance_com_enter();
    IWbemLocator *locator = NULL;
    if (FAILED(CoCreateInstance(&glance_CLSID_WbemLocator, NULL, CLSCTX_INPROC_SERVER, &glance_IID_IWbemLocator, (void **)&locator))) return 0;
    BSTR space = SysAllocString(L"ROOT\\WMI");
    IWbemServices *services = NULL;
    HRESULT hr = IWbemLocator_ConnectServer(locator, space, NULL, NULL, NULL, 0, NULL, NULL, &services);
    SysFreeString(space);
    IWbemLocator_Release(locator);
    if (FAILED(hr)) return 0;
    CoSetProxyBlanket((IUnknown *)services, RPC_C_AUTHN_WINNT, RPC_C_AUTHZ_NONE, NULL, RPC_C_AUTHN_LEVEL_CALL,
                      RPC_C_IMP_LEVEL_IMPERSONATE, NULL, EOAC_NONE);
    int changed = 0;
    IWbemClassObject *reading = first(services, L"SELECT CurrentBrightness FROM WmiMonitorBrightness WHERE Active=TRUE");
    IWbemClassObject *methods = first(services, L"SELECT * FROM WmiMonitorBrightnessMethods WHERE Active=TRUE");
    if (reading && methods) {
        VARIANT current, path;
        VariantInit(&current);
        VariantInit(&path);
        IWbemClassObject *klass = NULL, *signature = NULL, *arguments = NULL;
        BSTR klassName = SysAllocString(L"WmiMonitorBrightnessMethods");
        BSTR method = SysAllocString(L"WmiSetBrightness");
        if (SUCCEEDED(IWbemClassObject_Get(reading, L"CurrentBrightness", 0, &current, NULL, NULL)) &&
            SUCCEEDED(IWbemClassObject_Get(methods, L"__PATH", 0, &path, NULL, NULL)) && path.vt == VT_BSTR &&
            SUCCEEDED(IWbemServices_GetObject(services, klassName, 0, NULL, &klass, NULL)) &&
            SUCCEEDED(IWbemClassObject_GetMethod(klass, L"WmiSetBrightness", 0, &signature, NULL)) &&
            SUCCEEDED(IWbemClassObject_SpawnInstance(signature, 0, &arguments))) {
            VARIANT level;
            VariantInit(&level);
            if (SUCCEEDED(VariantChangeType(&level, &current, 0, VT_I4))) {
                int target = clamp_percent(level.lVal + delta);
                VARIANT timeout, brightness;
                VariantInit(&timeout);
                VariantInit(&brightness);
                timeout.vt = VT_I4;
                timeout.lVal = 0;
                brightness.vt = VT_UI1;
                brightness.bVal = (BYTE)target;
                if (SUCCEEDED(IWbemClassObject_Put(arguments, L"Timeout", 0, &timeout, 0)) &&
                    SUCCEEDED(IWbemClassObject_Put(arguments, L"Brightness", 0, &brightness, 0)) &&
                    SUCCEEDED(IWbemServices_ExecMethod(services, path.bstrVal, method, 0, NULL, arguments, NULL, NULL))) {
                    changed = 1;
                    *now = target;
                }
            }
            VariantClear(&level);
        }
        if (arguments) IWbemClassObject_Release(arguments);
        if (signature) IWbemClassObject_Release(signature);
        if (klass) IWbemClassObject_Release(klass);
        SysFreeString(klassName);
        SysFreeString(method);
        VariantClear(&current);
        VariantClear(&path);
    }
    if (reading) IWbemClassObject_Release(reading);
    if (methods) IWbemClassObject_Release(methods);
    IWbemServices_Release(services);
    return changed;
}

typedef struct monitors {
    int delta;
    int changed;
    int now;
} monitors;

static BOOL CALLBACK each_monitor(HMONITOR handle, HDC dc, LPRECT rect, LPARAM context) {
    (void)dc;
    (void)rect;
    monitors *m = (monitors *)context;
    DWORD count = 0;
    if (!GetNumberOfPhysicalMonitorsFromHMONITOR(handle, &count) || count == 0) return TRUE;
    PHYSICAL_MONITOR *list = calloc(count, sizeof(PHYSICAL_MONITOR));
    if (!list) return TRUE;
    if (GetPhysicalMonitorsFromHMONITOR(handle, count, list)) {
        for (DWORD i = 0; i < count; i++) {
            DWORD low = 0, current = 0, high = 0;
            if (!GetMonitorBrightness(list[i].hPhysicalMonitor, &low, &current, &high) || high <= low) continue;
            int span = (int)(high - low);
            int percent = (int)((current - low) * 100 + span / 2) / span;
            int target = clamp_percent(percent + m->delta);
            DWORD value = low + (DWORD)((target * span + 50) / 100);
            if (SetMonitorBrightness(list[i].hPhysicalMonitor, value)) {
                m->changed++;
                m->now = target;
            }
        }
        DestroyPhysicalMonitors(count, list);
    }
    free(list);
    return TRUE;
}

int glance_brightness_change(int delta_percent, int *now_percent) {
    int now = -1;
    int changed = panel(delta_percent, &now);
    monitors m = {delta_percent, 0, -1};
    EnumDisplayMonitors(NULL, NULL, each_monitor, (LPARAM)&m);
    if (m.changed && now < 0) now = m.now;
    if (now_percent) *now_percent = now;
    return changed + m.changed;
}

#endif
