// The default speaker and microphone through Core Audio: their level and
// mute, for the deck's volume keys and probes.
#ifdef _WIN32
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <mmdeviceapi.h>
#include <endpointvolume.h>

#include "CGlanceWin.h"
#include "common.h"

// The SDK declares these as extern; Glance defines its own copies.
static const CLSID glance_CLSID_MMDeviceEnumerator = {0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}};
static const IID glance_IID_IMMDeviceEnumerator = {0xA95664D2, 0x9614, 0x4F35, {0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6}};
static const IID glance_IID_IAudioEndpointVolume = {0x5CDF2C82, 0x841E, 0x4546, {0x97, 0x22, 0x0C, 0xF7, 0x40, 0x78, 0x22, 0x9A}};

/// The endpoint volume of the default render or capture device ("console"
/// role: what the system uses for everything but calls).
static HRESULT endpoint(int capture, IAudioEndpointVolume **out) {
    *out = NULL;
    glance_com_enter();
    IMMDeviceEnumerator *enumerator = NULL;
    HRESULT hr = CoCreateInstance(&glance_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &glance_IID_IMMDeviceEnumerator, (void **)&enumerator);
    if (FAILED(hr)) return hr;
    IMMDevice *device = NULL;
    hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, capture ? eCapture : eRender, eConsole, &device);
    IMMDeviceEnumerator_Release(enumerator);
    if (FAILED(hr)) return hr;
    hr = IMMDevice_Activate(device, &glance_IID_IAudioEndpointVolume, CLSCTX_ALL, NULL, (void **)out);
    IMMDevice_Release(device);
    return hr;
}

int glance_audio_read(int capture, float *level, int *muted) {
    IAudioEndpointVolume *volume = NULL;
    HRESULT hr = endpoint(capture, &volume);
    if (FAILED(hr)) return hr < 0 ? (int)hr : -1;
    float scalar = 0;
    BOOL mute = FALSE;
    hr = IAudioEndpointVolume_GetMasterVolumeLevelScalar(volume, &scalar);
    if (SUCCEEDED(hr)) hr = IAudioEndpointVolume_GetMute(volume, &mute);
    IAudioEndpointVolume_Release(volume);
    if (FAILED(hr)) return (int)hr;
    *level = scalar;
    *muted = mute ? 1 : 0;
    return 0;
}

int glance_audio_set_mute(int capture, int mute, int *now_muted) {
    IAudioEndpointVolume *volume = NULL;
    HRESULT hr = endpoint(capture, &volume);
    if (FAILED(hr)) return hr < 0 ? (int)hr : -1;
    BOOL current = FALSE;
    hr = IAudioEndpointVolume_GetMute(volume, &current);
    BOOL wanted = mute < 0 ? !current : (mute ? TRUE : FALSE);
    if (SUCCEEDED(hr)) hr = IAudioEndpointVolume_SetMute(volume, wanted, NULL);
    IAudioEndpointVolume_Release(volume);
    if (FAILED(hr)) return (int)hr;
    if (now_muted) *now_muted = wanted ? 1 : 0;
    return 0;
}

#endif
